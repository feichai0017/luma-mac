#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" \
    Sources/DailyMac/LiveQuota.swift Sources/DailyMac/QuotaProfile.swift Sources/DailyMac/AccountSources.swift Sources/DailyMac/AccountLocalQuota.swift Sources/DailyMac/AccountBook.swift Sources/DailyMac/AccountMonitor.swift \
    Sources/DailyMac/OpenCodeVersion.swift Sources/DailyMac/AccountAutoSetup.swift Sources/DailyMac/DefaultClientSwitch.swift Sources/DailyMac/DefaultClientIdentity.swift \
    Sources/DailyMac/ProviderUsage.swift Sources/DailyMac/CursorQuotaSession.swift \
    Tests/Smoke/AccountAutoSetupCases.swift Tests/Smoke/AccountSmoke.swift -o "$scratch/accounts"
"$scratch/accounts"
