#!/bin/bash
set -eu
project="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-usage-test.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  "$project/Sources/DailyMac/UsageAnalytics.swift" "$project/Sources/DailyMac/UsageSessionAttribution.swift" "$project/Sources/DailyMac/AntigravityStatusEvidence.swift" "$project/Sources/DailyMac/HarnessStatusEvidence.swift" "$project/Sources/DailyMac/UsageAgentSources.swift" "$project/Sources/DailyMac/UsageAntigravityEvents.swift" "$project/Sources/DailyMac/UsageHarnessEvents.swift" "$project/Sources/DailyMac/UsageLogReader.swift" \
  "$project/Sources/DailyMac/UsageSQLite.swift" "$project/Sources/DailyMac/UsageOpenCode.swift" "$project/Sources/DailyMac/OpenCodeSessions.swift" "$project/Tests/Smoke/UsageAnalyticsSmoke.swift" -o "$scratch/test"
"$scratch/test" "$scratch"
