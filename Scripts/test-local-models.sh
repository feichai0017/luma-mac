#!/bin/bash
set -eu
project="$(cd "$(dirname "$0")/.." && pwd)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-models-test.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  "$project/Sources/DailyMac/AgentCleanupJournal.swift" "$project/Sources/DailyMac/AgentRetentionSettings.swift" "$project/Sources/DailyMac/MaintenanceRule.swift" "$project/Sources/DailyMac/MaintenanceRuleStore.swift" "$project/Sources/DailyMac/AgentArtifacts.swift" "$project/Sources/DailyMac/AgentArtifactsFiles.swift" \
  "$project/Sources/DailyMac/AgentArtifactsCatalog.swift" "$project/Sources/DailyMac/CareFiles.swift" "$project/Sources/DailyMac/LocalModels.swift" \
  "$project/Sources/DailyMac/LocalModelsStores.swift" "$project/Tests/Smoke/LocalModelsSmoke.swift" -o "$scratch/test"
"$scratch/test" "$scratch"
