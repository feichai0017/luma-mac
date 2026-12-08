#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-provider-plugins.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{CPALocalAPI,CPAProviderPluginConfig,CPAProviderPlugins}.swift \
  Tests/Smoke/CPAProviderPluginSmoke.swift -o "$scratch/check"
mkdir "$scratch/mock"
"$scratch/check" "$scratch/mock"
if [[ $# -ge 1 ]]; then
    mkdir "$scratch/official"
    "$scratch/check" "$scratch/official" "$@"
fi
