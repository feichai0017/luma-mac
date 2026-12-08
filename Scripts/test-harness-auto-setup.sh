#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
swiftc -O -module-cache-path "$stage/modules" Sources/DailyMac/HarnessAutoSetup.swift Tests/Smoke/HarnessAutoSetupSmoke.swift -o "$stage/check"
"$stage/check" "$stage"
