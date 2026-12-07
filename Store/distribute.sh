#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$#" != 2 || ( "$1" != "--export" && "$1" != "--upload" ) ]]; then
    echo 'Usage: LUMA_STORE_TEAM=TEAM Store/distribute.sh --export|--upload NEW_OUTPUT_DIRECTORY' >&2
    exit 2
fi
mode="$1"
destination="$2"
if [[ ! "${LUMA_STORE_TEAM:-}" =~ ^[A-Z0-9]{10}$ || -e "$destination" ]]; then
    echo 'Supply a registered Team ID and a new output directory.' >&2
    exit 2
fi
mkdir -p "$destination"
destination="$(cd "$destination" && pwd)"
archive="$destination/LumaStore.xcarchive"
xcodebuild -project Store/LumaStore.xcodeproj -scheme LumaStore -configuration Release \
    -destination 'generic/platform=macOS' -allowProvisioningUpdates DEVELOPMENT_TEAM="$LUMA_STORE_TEAM" \
    -archivePath "$archive" archive
app="$archive/Products/Applications/Luma.app"
codesign --verify --deep --strict "$app"
options="$destination/ExportOptions.plist"
/usr/bin/python3 - "$options" "$LUMA_STORE_TEAM" "$mode" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump({"method": "app-store-connect", "teamID": sys.argv[2],
                  "destination": "upload" if sys.argv[3] == "--upload" else "export",
                  "signingStyle": "automatic", "manageAppVersionAndBuildNumber": False}, f)
PY
xcodebuild -exportArchive -allowProvisioningUpdates -archivePath "$archive" \
    -exportOptionsPlist "$options" -exportPath "$destination/Export"
