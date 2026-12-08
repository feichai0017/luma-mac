#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-prompts.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentMaintenancePrompts,AgentArtifactsCatalog}.swift Tests/Smoke/AgentMaintenancePromptsSmoke.swift -o "$scratch/run"
"$scratch/run"
