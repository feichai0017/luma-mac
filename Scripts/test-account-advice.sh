#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{AccountAdvice,AccountAdviceReport,AgentQuotaReport,LiveQuota,QuotaProfile,AccountSources,AccountBook,AccountMonitor}.swift \
    Sources/DailyMac/{OpenCodeVersion,AccountAutoSetup,DefaultClientSwitch,DefaultClientIdentity,ProviderUsage,CursorQuotaSession}.swift \
    Tests/Smoke/AccountAdviceSmoke.swift -o "$scratch/test"
"$scratch/test"
