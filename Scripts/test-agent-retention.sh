#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-retention.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,AgentArtifacts,AgentArtifactsFiles,AgentArtifactsCatalog,AgentCleanupJournal,MaintenanceReview}.swift \
  Tests/Smoke/AgentRetentionSettingsSmoke.swift -o "$scratch/run"
"$scratch/run" "$scratch"
