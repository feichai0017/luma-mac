#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
scratch=$(mktemp -d "$PWD/.build/luma-growth.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{AgentArtifactsCatalog,GrowthSnapshot,GrowthHistory,ProjectGrowthReport}.swift \
    Tests/Smoke/GrowthSmoke.swift -o "$scratch/verify"
"$scratch/verify"
