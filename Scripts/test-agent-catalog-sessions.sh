#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
swiftc -O -module-cache-path "$scratch/modules" Sources/DailyMac/{CallActivity,AgentClientConfig,AgentToolCatalog,AgentRemoteSkills,ProjectSessionFootprint,SessionLibrary,OpenCodeSessions,UsageAnalytics,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageSQLite,UsageOpenCode}.swift Tests/Smoke/AgentCatalogSessionsSmoke.swift -o "$scratch/test"
"$scratch/test" "$scratch"
