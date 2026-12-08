#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# -eq 1 && $1 != --native-volume ) ]]; then exit 2; fi
scratch="$(mktemp -d /private/tmp/luma-archives.XXXXXXXX)"
volume="$scratch/volume"
cleanup() {
    if [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$volume" || { echo "Could not detach fixture volume: $volume" >&2; return 1; }
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{ArchivedSessions,CareFiles,AgentCleanupJournal,AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,AgentArtifacts,AgentArtifactsCatalog,AgentArtifactsFiles}.swift \
    Tests/Smoke/ArchivedSessionsSmoke.swift -o "$scratch/run"
if [[ $# -eq 1 ]]; then
    mkdir "$volume"
    hdiutil create -quiet -volname LumaArchivedTest -size 64m -fs HFS+ "$scratch/fixture.dmg"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$scratch/fixture.dmg"
    "$scratch/run" "$volume/fixture" --native-volume
else
    "$scratch/run" "$scratch/fixture" --checks
fi
