#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d /private/tmp/luma-harness.XXXXXXXX)
trap 'rm -rf -- "$stage"' EXIT
swiftc -O -module-cache-path "$stage/modules" Sources/DailyMac/HarnessAutoSetup.swift Tests/Smoke/HarnessAutoSetupSmoke.swift -o "$stage/check"
"$stage/check" "$stage" > "$stage/plan"
node Tests/Smoke/HarnessAccountObserverSmoke.mjs "$stage/plan" "$stage"
tail -1 "$stage/plan"
if [[ "${1:-}" == "--native" ]]; then
    python3 Tests/Smoke/HarnessObserverNative.py "$stage/check" "$stage"
fi
