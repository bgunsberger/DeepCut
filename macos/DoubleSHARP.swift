import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers
import WebKit

@main
struct DoubleSHARPApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("Deep Cut") {
            Workspace(model: delegate.model)
                .frame(minWidth: 760, minHeight: 560)
        }
        .defaultSize(width: 1160, height: 820)
        .windowResizability(.contentMinSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let model = Reconstruction()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        model.stop()
    }
}

struct Photo {
    let url: URL
    let thumbnail: NSImage?

    init(url: URL) {
        self.url = url
        let image = CGImageSourceCreateWithURL(url as CFURL, nil).flatMap {
            CGImageSourceCreateThumbnailAtIndex($0, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 160
            ] as CFDictionary)
        }
        thumbnail = image.map { NSImage(cgImage: $0, size: .zero) }
    }
}

@MainActor
final class Reconstruction: ObservableObject {
    @Published var reference: Photo?
    @Published var second: Photo?
    @Published private(set) var status = "Choose two photos to begin."
    @Published private(set) var running = false
    @Published private(set) var failed = false
    @Published private(set) var comparison: URL?
    @Published private(set) var results: URL?

    private var process: Process?
    private var output: FileHandle?
    private var buffer = Data()
    private var diagnostic = ""

    var canRun: Bool {
        guard let reference, let second else { return false }
        return !running && reference.url.standardizedFileURL.resolvingSymlinksInPath()
            != second.url.standardizedFileURL.resolvingSymlinksInPath()
    }

    var samePhoto: Bool {
        reference != nil && second != nil && !running && !canRun
    }

    func choose(reference isReference: Bool) {
        let panel = NSOpenPanel()
        panel.title = isReference ? "Choose Reference Photo" : "Choose Second Photo"
        panel.allowedContentTypes = [.jpeg, .png]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let selected: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            guard let self, response == .OK, let url = panel.url else { return }
            self.clearComparison()
            if isReference { self.reference = Photo(url: url) }
            else { self.second = Photo(url: url) }
            self.updateSelectionStatus()
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: selected)
        } else {
            panel.begin(completionHandler: selected)
        }
    }

    func loadExample() {
        guard let resources = Bundle.main.resourceURL else { return }
        clearComparison()
        let tree = resources.appending(path: "Pipeline/examples/tree", directoryHint: .isDirectory)
        reference = Photo(url: tree.appending(path: "2026_10_L1101215.jpg"))
        second = Photo(url: tree.appending(path: "2026_10_L1101219.jpg"))
        updateSelectionStatus()
    }

    private func clearComparison() {
        stop()
        comparison = nil
        results = nil
        failed = false
    }

    private func updateSelectionStatus() {
        status = canRun ? "Ready to reconstruct." : "Choose two photos to begin."
    }

    func run() {
        guard canRun, let reference, let second, let resources = Bundle.main.resourceURL else { return }
        stop()
        comparison = nil
        diagnostic = ""
        buffer.removeAll()
        failed = false
        status = "Starting reconstruction…"
        do {
            let support = try FileManager.default.url(
                for: .applicationSupportDirectory, in: .userDomainMask,
                appropriateFor: nil, create: true
            )
            let destination = support.appending(path: "DoubleSHARP/Runs/\(UUID().uuidString)")
            results = destination
            let pipe = Pipe()
            let job = Process()
            job.executableURL = resources.appending(path: "Python/bin/python3.12")
            job.arguments = [
                resources.appending(path: "Pipeline/scripts/macos_run.py").path,
                destination.path, reference.url.path, second.url.path
            ]
            // Finder can supply a minimal environment. Resolve the bundle's runtime
            // directly and leave the user's model cache configuration available.
            var environment = ProcessInfo.processInfo.environment
            environment["PYTHONHOME"] = resources.appending(path: "Python").path
            environment["PYTHONNOUSERSITE"] = "1"
            environment["PYTHONDONTWRITEBYTECODE"] = "1"
            environment["PYTHONPATH"] = nil
            job.environment = environment
            job.standardOutput = pipe
            job.standardError = pipe
            let reader = pipe.fileHandleForReading
            reader.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                DispatchQueue.main.async {
                    guard let self, self.process === job else { return }
                    if data.isEmpty { self.finished() }
                    else { self.consume(data) }
                }
            }
            process = job
            output = reader
            running = true
            try job.run()
        } catch {
            stop()
            failed = true
            status = error.localizedDescription
        }
    }

    func revealResults() {
        guard let results, FileManager.default.fileExists(atPath: results.path) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([results])
    }

    func stop() {
        output?.readabilityHandler = nil
        output = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        running = false
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let end = buffer.firstIndex(of: 10) {
            let line = String(decoding: buffer[..<end], as: UTF8.self)
            buffer.removeSubrange(...end)
            if line.hasPrefix("[DoubleSHARP URL] "),
               let url = URL(string: String(line.dropFirst("[DoubleSHARP URL] ".count))) {
                comparison = url
                status = "Reconstruction complete"
                running = false
            } else if line.hasPrefix("[DoubleSHARP] ") {
                status = String(line.dropFirst("[DoubleSHARP] ".count)) + "…"
            } else if line.contains("Error:") {
                diagnostic = line
            }
        }
    }

    private func finished() {
        let completed = comparison != nil
        stop()
        failed = true
        comparison = nil
        if completed {
            status = "The comparison viewer stopped."
        } else if diagnostic.contains("Insufficient consistent pedestal") {
            status = "Too few matching depth pixels in the lower centre. Try a pair with clear overlap in that area."
        } else if diagnostic == "AssertionError" {
            status = "Reconstruction could not start on the Apple GPU. See run.log for details."
        } else {
            status = diagnostic.isEmpty ? "Reconstruction failed. See run.log in the results folder." : diagnostic
        }
    }
}

struct Workspace: View {
    @ObservedObject var model: Reconstruction
    @Environment(\.colorScheme) private var colorScheme

    private static let wordmarkImage = Bundle.main.url(forResource: "DeepCutWordmark", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                wordmark
                Spacer()
                Button("Use Tree Example", action: model.loadExample)
                    .disabled(model.running)
            }

            HStack(spacing: 12) {
                photoPicker("Reference photo", caption: "Sets the appearance and camera framing", photo: model.reference) {
                    model.choose(reference: true)
                }
                photoPicker("Second photo", caption: "Adds another viewpoint for depth", photo: model.second) {
                    model.choose(reference: false)
                }
            }

            HStack(spacing: 12) {
                Button("Run Reconstruction", action: model.run)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .keyboardShortcut(.return, modifiers: [.command])
                    .disabled(!model.canRun)
                if model.running { ProgressView().controlSize(.small) }
                Text(model.samePhoto ? "Choose two different views." : model.status)
                    .font(.callout)
                    .foregroundStyle(model.failed ? Color.red : Color.secondary)
                    .lineLimit(3)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("runStatus")
                Spacer(minLength: 8)
                if model.results != nil && !model.running {
                    Button("Show Results in Finder", action: model.revealResults)
                }
            }

            Group {
                if let url = model.comparison {
                    ComparisonWebView(url: url).id(url)
                } else {
                    VStack(spacing: 10) {
                        Image(systemName: model.running ? "cpu" : "square.split.2x1")
                            .font(.system(size: 32, weight: .light))
                        Text(model.running ? "Building the comparison" : "Compare two reconstructions")
                            .font(.title3.weight(.medium))
                        Text("Choose overlapping JPEG or PNG photos of the same scene.")
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(.quaternary.opacity(0.27), in: RoundedRectangle(cornerRadius: 14))
            .clipShape(RoundedRectangle(cornerRadius: 14))
        }
        .padding(22)
    }

    @ViewBuilder
    private var wordmark: some View {
        if let image = Self.wordmarkImage {
            let ink = colorScheme == .dark ? Color.primary : Color(red: 0.05, green: 0.23, blue: 0.20)
            ink
                .frame(width: 160, height: 37)
                .mask {
                    // Use the lettering as a mask so the approved ivory artwork can sit on either window appearance.
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 224, height: 224.0 / 3)
                        .contrast(2)
                        .colorInvert()
                        .luminanceToAlpha()
                        .offset(y: -3)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Deep Cut")
                .accessibilityAddTraits(.isHeader)
        } else {
            Text("Deep Cut").font(.system(size: 30, weight: .semibold))
        }
    }

    private func photoPicker(_ title: String, caption: String, photo: Photo?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Group {
                    if let thumbnail = photo?.thumbnail {
                        Image(nsImage: thumbnail).resizable().scaledToFill()
                    } else {
                        Image(systemName: "photo").font(.title2).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 64, height: 52)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 7))
                .clipShape(RoundedRectangle(cornerRadius: 7))

                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.headline)
                    Text(photo?.url.lastPathComponent ?? caption)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 6)
                Image(systemName: "folder").foregroundStyle(.secondary)
            }
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.37), in: RoundedRectangle(cornerRadius: 10))
        }
        .buttonStyle(.plain)
        .disabled(model.running)
        .accessibilityLabel("Choose \(title)")
        .accessibilityValue(photo?.url.lastPathComponent ?? "No photo selected")
    }
}

struct ComparisonWebView: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView()
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {}
}
