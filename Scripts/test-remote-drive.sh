#!/bin/bash
set -eu
project="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-remote-drive-test.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  "$project/Sources/DailyMac/ToolProcess.swift" "$project/Sources/DailyMac/RemoteDrive.swift" "$project/Sources/DailyMac/RemoteDuplicates.swift" \
  "$project/Tests/Smoke/RemoteDriveSmoke.swift" -o "$scratch/remote-smoke"
"$scratch/remote-smoke"
