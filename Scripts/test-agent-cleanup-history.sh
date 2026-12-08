#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 0 && ( $# -ne 1 || $1 != --native-volume ) ]]; then
    echo "Usage: $0 [--native-volume]" >&2
    exit 2
fi
scratch="$(mktemp -d /private/tmp/luma-history.XXXXXXXX)"
volume="$scratch/volume"
cleanup() {
    if [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$volume" || { echo "Could not detach test volume: $volume" >&2; return 1; }
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
xcrun swiftc -O -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentCleanupJournal,AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,AgentArtifacts,AgentArtifactsCatalog,AgentArtifactsFiles}.swift \
  Tests/Smoke/AgentCleanupHistorySmoke.swift -o "$scratch/check"
if [[ $# == 1 ]]; then
    mkdir "$volume"
    hdiutil create -quiet -volname LumaUndoTest -size 64m -fs HFS+ "$scratch/blank.dmg"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$scratch/blank.dmg"
    "$scratch/check" "$scratch" "$volume"
else
    "$scratch/check" "$scratch"
fi
