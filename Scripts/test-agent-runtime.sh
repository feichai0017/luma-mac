#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "/private/tmp/luma-agent-runtime.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
export MACOSX_DEPLOYMENT_TARGET=14.0
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/AgentRuntime{,Timing,View}.swift Sources/DailyMac/LumaDesign.swift \
    Sources/DailyMac/AgentArtifacts{Files,Catalog}.swift Sources/DailyMac/{AntigravityStatusEvidence,HarnessStatusEvidence}.swift Sources/DailyMac/Usage{Analytics,SessionAttribution,AgentSources,AntigravityEvents,HarnessEvents,LogReader,SQLite,OpenCode}.swift \
    Sources/DailyMac/OpenCodeSessions.swift Tests/Smoke/AgentRuntimeSmoke.swift -o "$scratch/test"
"$scratch/test" "$scratch"
