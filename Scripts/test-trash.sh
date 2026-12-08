#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-trash-test.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/ScanActivity.swift Sources/DailyMac/Engine.swift Sources/DailyMac/HarnessUsage.swift Sources/DailyMac/TrashPlan.swift \
    Tests/Smoke/TrashPlanSmoke.swift -o "$scratch/run"
"$scratch/run" "$scratch"
