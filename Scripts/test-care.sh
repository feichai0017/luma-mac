#!/bin/bash
set -eu
project="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-care-test.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  "$project/Sources/DailyMac/CareFiles.swift" "$project/Sources/DailyMac/CareApps.swift" "$project/Sources/DailyMac/AppPreferenceReset.swift" "$project/Sources/DailyMac/AppPrivacy.swift" \
  "$project/Sources/DailyMac/CloudFiles.swift" "$project/Tests/Smoke/CareSmoke.swift" -o "$scratch/care-smoke"
"$scratch/care-smoke" "$scratch"
