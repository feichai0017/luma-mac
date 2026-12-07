#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
scratch=$(mktemp -d)
trap 'rm -rf -- "$scratch"' EXIT
swiftc -module-cache-path "$scratch/modules" Sources/DailyMac/{SessionLibrary,AgentClientConfig,LocalGatewayProtocol,GatewayPool,GatewayTariff,GatewayMeter,LocalGatewayServer}.swift \
    Tests/Smoke/GatewayClientFixture.swift -o "$scratch/server"
python3 Tests/Smoke/GatewayClients.py "$scratch"
