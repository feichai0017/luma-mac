#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" Sources/DailyMac/GatewayPool.swift Sources/DailyMac/GatewayPoolOAuth.swift \
    Sources/DailyMac/LocalGatewayProtocol.swift Sources/DailyMac/GatewayTariff.swift Sources/DailyMac/GatewayMeter.swift Sources/DailyMac/LocalGatewayServer.swift Tests/Smoke/GatewayPoolSmoke.swift -o "$scratch/pool"
"$scratch/pool"
