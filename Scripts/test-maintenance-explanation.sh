#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-maintenance-explanation.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{LocalModelAutoSetup,OpenCodeVersion,DefaultClientSwitch,SessionLibrary,UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode,OpenCodeSessions,SessionOperations,SessionResumeTerminal,SessionSearch,SessionHistoryIndex,SessionHistoryFiles,SessionHistoryOpenCode,AgentArtifactsCatalog,LumaDesign,MaintenanceExplanation,MaintenanceExplanationView}.swift \
    Tests/Smoke/MaintenanceExplanationSmoke.swift -o "$scratch/check"
python3 Tests/Smoke/MaintenanceExplanationFixture.py "$scratch/check"
