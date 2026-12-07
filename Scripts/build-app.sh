#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release "$@"
bin_dir="$(swift build -c release "$@" --show-bin-path)"
xcodebuild -quiet -project Vendor/PureMac/PureMac.xcodeproj -scheme PureMac \
    -destination 'generic/platform=macOS' -configuration Release -derivedDataPath .build/puremac \
    "ARCHS=$(lipo -archs "$bin_dir/Luma")" PRODUCT_BUNDLE_IDENTIFIER=org.lumaworkbench.DailyMac.Tools \
    CODE_SIGNING_ALLOWED=NO SWIFT_SUPPRESS_WARNINGS=YES build
/usr/bin/python3 Scripts/package-app.py "$bin_dir/Luma" ".build/puremac/Build/Products/Release/PureMac.app"
