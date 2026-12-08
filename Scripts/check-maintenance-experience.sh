#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-review-experience.XXXXXXXX)"
volume="$scratch/volume"
finish() {
    if [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$volume" || return 1
    fi
    rm -rf -- "$scratch"
}
trap finish EXIT
swift build
arch="$(uname -m)"
build="$(swift build --show-bin-path)"
if [[ -f "$build/Modules/DailyMac.swiftmodule" ]]; then
    imports="$build/Modules"; objects="$build/DailyMac.build"; shared=("$build"/PureMacKit.build/*.o)
else
    imports=".build/out/Intermediates.noindex/DailyMac.build/Debug/Luma-p.build/Objects-normal/$arch"
    objects="$imports"; shared=("$build/PureMacKit.o")
fi
inputs=()
for object in "$objects"/*.o; do
    case "$(basename "$object")" in Application.o|Application.swift.o) continue;; esac
    inputs+=("$object")
done
xcrun swiftc -swift-version 5 -target "$arch-apple-macos14.0" -parse-as-library \
    -module-cache-path "$scratch/modules" -I "$imports" -I "$build" \
    Tests/Smoke/MaintenanceExperience.swift "${inputs[@]}" "${shared[@]}" -o "$scratch/run"
mkdir "$volume"
hdiutil create -quiet -volname LumaReviewFixture -size 64m -fs HFS+ "$scratch/fixture.dmg"
hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$scratch/fixture.dmg"
PACKAGE_RESOURCE_BUNDLE_PATH="$build" "$scratch/run" "$volume"
