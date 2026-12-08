#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-mcp-onboard.XXXXXXXX)"
trap 'rm -rf "$scratch"' EXIT
swiftc -O -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{SessionLibrary,AgentClientConfig,AgentToolCatalog,OpenCodeVersion,MCPAutoSetupJSON,MCPAutoSetup,MCPAutoSetupView}.swift \
    Tests/Smoke/MCPAutoSetupSmoke.swift -o "$scratch/check"
"$scratch/check" "$scratch"
if [[ ${1:-} == --native ]]; then
    : "${LUMA_MCP_CLI:?Set LUMA_MCP_CLI to the Luma executable}"
    : "${CODEX_BIN:?}" "${CLAUDE_BIN:?}" "${OPENCODE_BIN:?}" "${GEMINI_BIN:?}"
    mkdir "$scratch/native"
    "$scratch/check" "$scratch/native" --native
    python3 Tests/Smoke/MCPAutoSetupNative.py "$scratch/native/test-user"
    "$scratch/check" "$scratch/native" --remove
    python3 Tests/Smoke/MCPAutoSetupNative.py "$scratch/native/test-user" --removed
fi
