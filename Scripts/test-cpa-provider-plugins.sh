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
    if [[ "${2:-}" == "--verified-archive" ]]; then
        # Published SHA-256 of gemini-cli_1.0.0_darwin_arm64.zip, checked against
        # both GitHub release metadata and the release's checksums.txt.
        [[ "$(shasum -a 256 "$3" | cut -d' ' -f1)" == "416499f375bacee7518b5d827f16ffe22afc471ef3b94823d65c0a1c37425a61" ]]
        /usr/bin/unzip -p "$3" gemini-cli.dylib > "$scratch/verified.dylib"
        "$scratch/check" "$scratch/official" "$1" --verified-library "$scratch/verified.dylib"
    else
        "$scratch/check" "$scratch/official" "$@"
    fi
fi
