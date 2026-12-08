#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# -gt 1 || ( $# == 1 && $1 != --native ) ]]; then echo "Usage: $0 [--native]" >&2; exit 2; fi
scratch="$(mktemp -d /private/tmp/luma-default-clients.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -O -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{OpenCodeVersion,AccountAutoSetup,DefaultClientSwitch,DefaultClientIdentity,LiveQuota,QuotaProfile,AccountSources,AccountLocalQuota,AccountBook,AccountMonitor,ProviderUsage,CursorQuotaSession}.swift \
    Tests/Smoke/DefaultClientSmoke.swift -o "$scratch/check"
"$scratch/check" "$scratch"
if [[ $# -eq 1 ]]; then
    mkdir "$scratch/native"
    python3 Tests/Smoke/DefaultNativeClients.py "$scratch/check" "$scratch/native"
fi
