#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch="$(mktemp -d "${TMPDIR:-/tmp}/luma-litellm-smoke.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{LiteLLMConnector,SessionLibrary}.swift Tests/Smoke/LiteLLMConnectorSmoke.swift -o "$scratch/run"
"$scratch/run"
if [ -n "${LUMA_TEST_LITELLM:-}" ]; then
    python3 Tests/Smoke/LiteLLMLoopback.py "$scratch/run" "$LUMA_TEST_LITELLM"
fi
