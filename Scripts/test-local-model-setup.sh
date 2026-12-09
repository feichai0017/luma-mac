#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
stage="$(mktemp -d /private/tmp/luma-local-models.XXXXXXXX)"
trap 'rm -rf -- "$stage"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$stage/modules" \
    Sources/DailyMac/{LocalModelAutoSetup,OpenCodeVersion,DefaultClientSwitch,SessionLibrary,UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode,OpenCodeSessions,SessionOperations,SessionResumeTerminal,SessionSearch,SessionHistoryIndex,SessionHistoryFiles,SessionHistoryOpenCode}.swift \
    Tests/Smoke/LocalModelSetupSmoke.swift -o "$stage/check"
python3 Tests/Smoke/LocalModelSetup.py "$stage"
