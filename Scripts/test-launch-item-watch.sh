#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-launch-watch.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/LaunchItemWatch.swift Tests/Smoke/LaunchItemWatchSmoke.swift -o "$scratch/test"
"$scratch/test" "$scratch"
