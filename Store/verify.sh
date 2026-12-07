#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
work="$(mktemp -d "${TMPDIR:-/tmp}/luma-store-verify.XXXXXXXX")"
mkdir -p .build
sentinel="$(mktemp "$PWD/.build/unselected-store-fixture.XXXXXXXX")"
trap 'rm -rf -- "$work"; rm -f -- "$sentinel"' EXIT
echo 'Synthetic unselected file' > "$sentinel"
project=(-project Store/LumaStore.xcodeproj -scheme LumaStore CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual ENABLE_DEBUG_DYLIB=NO)
archive="$work/LumaStore.xcarchive"
xcodebuild -quiet "${project[@]}" -configuration Release -destination 'generic/platform=macOS' \
    -derivedDataPath "$work/release" -archivePath "$archive" archive
app="$archive/Products/Applications/Luma.app"
codesign --verify --deep --strict "$app"
codesign --display --entitlements - --xml "$app" > "$work/entitlements.plist" 2>/dev/null
/usr/bin/python3 - "$app" "$work/entitlements.plist" <<'PY'
import plistlib, sys
from pathlib import Path
app, plist = map(Path, sys.argv[1:])
with plist.open("rb") as f:
    grants = plistlib.load(f)
assert grants == {
    "com.apple.security.app-sandbox": True,
    "com.apple.security.network.client": True,
    "com.apple.security.files.user-selected.read-only": True,
}, grants
with (app/"Contents/Info.plist").open("rb") as f:
    info = plistlib.load(f)
assert info["CFBundleIconFile"] and info["LSMinimumSystemVersion"] == "14.0"
assert (app/"Contents/Resources/PrivacyInfo.xcprivacy").is_file()
assert not (app/"Contents/Helpers").exists()
PY
xcodebuild -quiet "${project[@]}" -configuration Debug -destination "platform=macOS,arch=$(uname -m)" \
    -derivedDataPath "$work/check" "SWIFT_ACTIVE_COMPILATION_CONDITIONS=LUMA_STORE STORE_SMOKE" build
"$work/check/Build/Products/Debug/Luma.app/Contents/MacOS/Luma" --sandbox-smoke "$sentinel"
if [[ -n "${LUMA_STORE_ARCHIVE_PATH:-}" ]]; then
    [[ ! -e "$LUMA_STORE_ARCHIVE_PATH" ]] || { echo "Archive destination already exists" >&2; exit 1; }
    ditto "$archive" "$LUMA_STORE_ARCHIVE_PATH"
fi
