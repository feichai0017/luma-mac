#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/luma-cc-import.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{CCSwitchImport,CareFiles,GatewayPool,GatewayPoolOAuth,GatewayTariff,GatewayMeter,LocalGatewayProtocol,LocalGatewayServer,UsageSQLite,UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageOpenCode,OpenCodeSessions}.swift \
    Tests/Smoke/CCSwitchImportSmoke.swift -o "$scratch/test"
"$scratch/test"
