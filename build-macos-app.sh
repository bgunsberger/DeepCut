#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"

if [[ "$(uname -m)" != arm64 ]]; then
  echo 'Deep Cut.app requires an Apple Silicon Mac.' >&2
  exit 1
fi
if [[ ! -x .venv/bin/python || ! -f vendor/free-splatter.cpp/web/index.html ]]; then
  echo 'Run ./setup-sharp-multiview.sh before building the app.' >&2
  exit 1
fi

python_base="$(.venv/bin/python -c 'import sys; print(sys.base_prefix)')"
packages="$(.venv/bin/python -c 'import sysconfig; print(sysconfig.get_path("purelib"))')"
mkdir -p output
build="$(mktemp -d "${TMPDIR:-/tmp}/doublesharp-app.XXXXXXXX")"
trap 'rm -rf "$build"' EXIT

app="$build/Deep Cut.app"
resources="$app/Contents/Resources"
pipeline="$resources/Pipeline"
mkdir -p "$app/Contents/MacOS" "$pipeline/examples/tree" "$pipeline/vendor"
cp macos/Info.plist "$app/Contents/"
cp macos/Assets/DeepCutWordmark.png "$resources/"

iconset="$build/DeepCut.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" macos/Assets/DeepCutIcon.png \
    --out "$iconset/icon_${size}x${size}.png" >/dev/null
  sips -z "$((size * 2))" "$((size * 2))" macos/Assets/DeepCutIcon.png \
    --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil --convert icns --output "$resources/DeepCut.icns" "$iconset"

swiftc -O -parse-as-library -target arm64-apple-macosx14.0 \
  -module-cache-path "$build/modules" macos/DoubleSHARP.swift \
  -o "$app/Contents/MacOS/DoubleSHARP"

ditto "$python_base" "$resources/Python"
ditto "$packages" "$resources/Python/lib/python3.12/site-packages"
cp run-sharp-multiview.sh LICENSE NOTICE THIRD_PARTY.md "$pipeline/"
for dir in scripts web licenses; do
  rsync -a --exclude=__pycache__ "$dir/" "$pipeline/$dir/"
done
for dir in vendor/ml-sharp/src vendor/Depth-Anything-3/src vendor/free-splatter.cpp/web; do
  ditto "$dir" "$pipeline/$dir"
done
cp examples/tree/*.jpg "$pipeline/examples/tree/"
# Source files may carry Finder metadata that is invalid inside a signed bundle.
xattr -cr "$app"
codesign --force --sign - "$app"
codesign --verify --strict "$app"

destination="$PWD/output/Deep Cut.app"
if [[ -e "$destination" ]]; then
  mv "$destination" "$build/previous.app"
fi
if ! mv "$app" "$destination"; then
  if [[ -d "$build/previous.app" ]]; then mv "$build/previous.app" "$destination"; fi
  exit 1
fi
echo "$destination"
