#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-project-review.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{CareFiles,AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,AgentArtifacts,AgentCleanupJournal,AgentArtifactsFiles,AgentArtifactsCatalog,ProjectBuildReview}.swift \
  Tests/Smoke/ProjectBuildReviewSmoke.swift -o "$scratch/run"
"$scratch/run" "$scratch"
