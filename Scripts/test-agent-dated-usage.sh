#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-dated.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode,OpenCodeSessions}.swift \
    Tests/Smoke/{DatedAgentUsageSmoke,UsageSessionAttributionSmoke}.swift -o "$scratch/test"
"$scratch/test" "$scratch"
