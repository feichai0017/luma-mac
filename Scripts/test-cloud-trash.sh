#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/CloudTrashClient.swift Sources/DailyMac/CloudTrashRecovery.swift Sources/DailyMac/CloudTrashStore.swift Sources/DailyMac/CloudTrashOAuth.swift \
    Tests/Smoke/CloudTrashSmoke.swift -o "$scratch/cloud"
"$scratch/cloud" "$scratch"
