#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
swiftc -O -swift-version 5 -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode,SessionLibrary,OpenCodeSessions,SessionOperations,SessionResumeTerminal,LocalModelAutoSetup,OpenCodeVersion,DefaultClientSwitch,GatewayPeerTunnel,SessionSearch,SessionHistoryIndex,SessionHistoryFiles,SessionHistoryOpenCode,SessionHistoryView,SessionActionsView,SessionLibraryView,OpenCodeSessionsView,LumaDesign}.swift \
    Tests/Smoke/SessionExportSmoke.swift -o "$scratch/test"
"$scratch/test" "$scratch"
