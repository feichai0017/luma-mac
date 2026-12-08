#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-maintenance-schedule.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentRetentionSettings,AgentArtifacts,AgentArtifactsFiles,AgentArtifactsCatalog,AgentCleanupJournal,MaintenanceReview,MaintenanceSchedule}.swift \
  Tests/Smoke/MaintenanceScheduleSmoke.swift -o "$scratch/run"
"$scratch/run" "$scratch"
