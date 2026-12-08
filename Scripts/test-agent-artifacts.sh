#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "/private/tmp/luma-agent-artifacts.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/AgentCleanupJournal.swift Sources/DailyMac/AgentRetentionSettings.swift Sources/DailyMac/{MaintenanceRule,MaintenanceRuleStore}.swift Sources/DailyMac/AgentArtifacts{,Files,Catalog}.swift Tests/Smoke/AgentArtifactsSmoke.swift -o "$scratch/run"
"$scratch/run" "$scratch"
