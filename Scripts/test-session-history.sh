#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-full-history.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
swiftc -O -swift-version 5 -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode,SessionLibrary,SessionOperations,SessionResumeTerminal,LocalModelAutoSetup,OpenCodeVersion,DefaultClientSwitch,OpenCodeSessions,SessionSearch,SessionHistoryIndex,SessionHistoryFiles,SessionHistoryOpenCode,SessionHistoryView,LumaDesign}.swift \
    Tests/Smoke/SessionHistorySmoke.swift -o "$scratch/verify"
"$scratch/verify" "$scratch"
