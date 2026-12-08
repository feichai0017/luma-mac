#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf -- "$scratch"' EXIT
swiftc -swift-version 5 -module-cache-path "$scratch/modules" Sources/DailyMac/{GatewayPool,LocalGatewayProtocol,GatewayTariff,GatewayMeter,CPARelease,CPALocalAPI,CPACompatibleUpstreams,CPAProviderPluginConfig,CPAManagedService}.swift Tests/Smoke/CPACompatibleUpstreamsSmoke.swift -o "$scratch/verify"
if [[ $# == 2 ]]; then
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))' "$scratch/verify" "$scratch" "$1" "$2"
else
    "$scratch/verify" "$scratch"
fi
