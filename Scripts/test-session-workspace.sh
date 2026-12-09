#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
swiftc -O -module-cache-path "$scratch/modules" Sources/DailyMac/{SessionLibrary,AgentClientConfig,CallActivity,UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode}.swift Tests/Smoke/SessionWorkspaceSmoke.swift -o "$scratch/test"
"$scratch/test" "$scratch"
