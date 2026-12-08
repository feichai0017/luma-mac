#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
swiftc -swift-version 5 -module-cache-path "$scratch/modules" Sources/DailyMac/{GatewayPool,LocalGatewayProtocol,GatewayTariff,GatewayMeter,GatewayUsageReport,GatewayJournal,CPARelease,CPALocalAPI,CPAManagedService,CPACompatibleUpstreams,CPAProviderPluginConfig,CPAUsageQueue}.swift \
    Tests/Smoke/GatewayMeterSmoke.swift -o "$scratch/run"
"$scratch/run" "$scratch" "$@"
