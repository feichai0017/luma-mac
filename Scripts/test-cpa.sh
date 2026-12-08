#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/AgentClientConfig.swift Sources/DailyMac/CPALocalAPI.swift Sources/DailyMac/CPAClientLauncher.swift \
    Tests/Smoke/CPASmoke.swift -o "$scratch/cpa"
"$scratch/cpa"
if [[ $# == 1 ]]; then
    python3 Tests/Smoke/CPAOfficialCatalog.py "$1" "$scratch/cpa"
fi
