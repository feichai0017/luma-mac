#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
[[ $# -eq 0 || ( $# -eq 1 && $1 == --native-volume ) ]] || exit 2
scratch="$(mktemp -d /private/tmp/luma-login-test.XXXXXXXX)"
volume="$scratch/volume"
cleanup() {
    if [[ -d "$volume" && "$(stat -f %d "$volume")" != "$(stat -f %d "$scratch")" ]]; then
        hdiutil detach -quiet "$volume" || { echo "Could not detach the test volume" >&2; return 1; }
    fi
    rm -rf -- "$scratch"
}
trap cleanup EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,AgentArtifacts,AgentArtifactsCatalog,AgentArtifactsFiles,AgentCleanupJournal,BrokenLoginItems,BrokenLoginItemsView}.swift \
  Tests/Smoke/BrokenLoginSmoke.swift -o "$scratch/test"
if [[ $# -eq 0 ]]; then
    "$scratch/test" "$scratch"
else
    mkdir "$volume"
    hdiutil create -quiet -volname LumaLoginTest -size 64m -fs HFS+ "$scratch/image.dmg"
    hdiutil attach -quiet -nobrowse -noautoopen -mountpoint "$volume" "$scratch/image.dmg"
    "$scratch/test" "$scratch" "$volume"
fi
