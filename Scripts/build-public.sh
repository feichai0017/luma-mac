#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
project="$PWD"
scratch="$(mktemp -d /private/tmp/luma-release.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT

# SwiftPM generates a development resource fallback containing the build path.
# Stage the project outside the home directory for distributable archives.
staged="$scratch/source"
mkdir -p "$staged"
/usr/bin/rsync -r --exclude=.git --exclude=.build --exclude=.swiftpm --exclude=dist \
    --exclude=xcuserdata --exclude=.DS_Store "$project/" "$staged/"
(cd "$staged" && bash Scripts/build-app.sh "$@")

app="$staged/dist/Luma.app"
info="$app/Contents/Info.plist"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$info")"
arch="$(/usr/bin/lipo -archs "$app/Contents/MacOS/Luma")"
case "$arch" in
    arm64|x86_64) ;;
    'arm64 x86_64'|'x86_64 arm64') arch=universal ;;
    *) echo "Unsupported architecture: $arch" >&2; exit 1 ;;
esac

/usr/bin/python3 - "$app" <<'PY'
from pathlib import Path
import sys
home = str(Path.home()).encode()
app = Path(sys.argv[1])
for executable in [app/"Contents/MacOS/Luma", *(app/"Contents/Library/SystemExtensions").glob("*.systemextension/Contents/MacOS/*")]:
    if home != b"/" and home in executable.read_bytes():
        raise SystemExit(f"Refusing to publish a binary containing the build user's home: {executable.name}")
PY
mkdir -p "$project/dist"
asset="$project/dist/Luma-$version-macOS-$arch.zip"
tmp_asset="$(mktemp "$project/dist/.luma-archive.XXXXXXXX")"
cp "$staged/dist/Luma.zip" "$tmp_asset"
mv -f "$tmp_asset" "$asset"
/usr/bin/shasum -a 256 "$asset"
