#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-agy-status.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
swiftc -O -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{SessionLibrary,AgentClientConfig,AgentToolCatalog,OpenCodeVersion,MCPAutoSetupJSON,MCPAutoSetup,AntigravityStatusEvidence,AntigravityStatusLine}.swift \
    Tests/Smoke/AntigravityTrackingSmoke.swift -o "$scratch/check"
"$scratch/check" "$scratch"
