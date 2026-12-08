#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -ne 0 && ( $# -ne 1 || $1 != --native-volume ) ]]; then exit 2; fi
scratch="$(mktemp -d /private/tmp/luma-yaml.XXXXXXXX)"
volume="$scratch/volume"
cleanup() {
    if [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$volume" || return 1
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{MaintenanceRule,MaintenanceRuleStore,MaintenanceRuleSettingsView,MaintenanceReview,AgentRetentionSettings,AgentArtifacts,AgentArtifactsCatalog,AgentArtifactsFiles,AgentCleanupJournal,LumaDesign}.swift \
    Tests/Smoke/MaintenanceRuleSmoke.swift -o "$scratch/check"
if [[ $# -eq 1 ]]; then
    mkdir "$volume"
    hdiutil create -quiet -volname LumaCustomRulesTest -size 64m -fs HFS+ "$scratch/fixture.dmg"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$scratch/fixture.dmg"
    "$scratch/check" "$volume/fixture" --native-volume
else
    "$scratch/check" "$scratch"
fi
