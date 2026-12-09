#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-science.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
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
    Tests/Smoke/ClaudeScienceSmoke.swift "${inputs[@]}" "${shared[@]}" -o "$scratch/research"
PACKAGE_RESOURCE_BUNDLE_PATH="$build" python3 Tests/Smoke/ClaudeScienceGateway.py "$scratch/research" "$scratch"
