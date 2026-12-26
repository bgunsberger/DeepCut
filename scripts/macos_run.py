"""Run reconstruction and serve its comparison to the app's embedded WebView."""
import os
import secrets
import signal
import subprocess
import sys
from functools import partial
from http import HTTPStatus
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit

from run_paths import ROOT

ASSETS = frozenset({
    "comparison.html", "sharp-viewer.html", "second-view-camera.json",
    "sharp-baseline.splat", "sharp-conditioned-native.splat",
    "sharp-baseline.ply", "sharp-conditioned-native.ply",
    "conditioned-native-report.json", "input-0.jpg", "input-1.jpg",
})


class ComparisonHandler(SimpleHTTPRequestHandler):
    def __init__(self, *args, directory, token, **kwargs):
        self.prefix = f"/{token}/"
        super().__init__(*args, directory=directory, **kwargs)

    def send_head(self):
        path = urlsplit(self.path).path
        if (self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}"
                or not path.startswith(self.prefix)
                or path[len(self.prefix):] not in ASSETS):
            self.send_error(HTTPStatus.NOT_FOUND)
            return None
        self.path = "/" + path[len(self.prefix):]
        return super().send_head()

    def log_message(self, format, *args):
        pass


def reconstruct(output, reference, second):
    env = {
        **os.environ,
        "DOUBLESHARP_OUTPUT_DIR": str(output),
        "DOUBLESHARP_PYTHON": sys.executable,
        "PYTHONDONTWRITEBYTECODE": "1",
        "MPLCONFIGDIR": str(output.parent.parent / "Matplotlib"),
    }
    with (output / "run.log").open("w") as log:
        child = subprocess.Popen(
            ["/bin/bash", str(ROOT / "run-sharp-multiview.sh"), reference, second],
            env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
            text=True, errors="replace", start_new_session=True,
        )

        def terminate(signum, frame):
            if child.poll() is None:
                os.killpg(child.pid, signal.SIGTERM)
            raise SystemExit(128 + signum)

        previous_handler = signal.signal(signal.SIGTERM, terminate)
        try:
            for line in child.stdout:
                log.write(line)
                log.flush()
                print(line, end="", flush=True)
            return child.wait()
        finally:
            signal.signal(signal.SIGTERM, previous_handler)


def main():
    output, reference, second = map(Path, sys.argv[1:])
    output.mkdir(parents=True)
    result = reconstruct(output, str(reference), str(second))
    if result:
        return result

    comparison = (ROOT / "web/sharp-conditioned-comparison.html").read_text()
    comparison = comparison.replace("/output/sharp-multiview/", "./").replace(
        "</style>", "main > h1, .artifact-links {display:none}</style>"
    )
    (output / "comparison.html").write_text(comparison)
    token = secrets.token_urlsafe(24)
    handler = partial(ComparisonHandler, directory=output, token=token)
    with ThreadingHTTPServer(("127.0.0.1", 0), handler) as server:
        print(f"[DoubleSHARP URL] http://127.0.0.1:{server.server_port}/{token}/comparison.html", flush=True)
        server.serve_forever()


if __name__ == "__main__":
    raise SystemExit(main())
