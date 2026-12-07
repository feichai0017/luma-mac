#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" Sources/DailyMac/{CPALocalAPI,ClaudeDesktopRestore,ClaudeDesktopRestoreView,ClaudeDesktopSetupView}.swift \
    Tests/Smoke/{ClaudeDesktopProfileSmoke,ClaudeDesktopRestoreSmoke}.swift -o "$scratch/check"
"$scratch/check" "$scratch" "$@"
