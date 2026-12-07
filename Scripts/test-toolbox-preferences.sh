#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" Sources/DailyMac/ToolboxPreferences.swift Tests/Smoke/ToolboxPreferencesSmoke.swift -o "$scratch/verify"
"$scratch/verify"
