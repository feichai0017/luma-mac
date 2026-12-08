#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=$(mktemp -d /private/tmp/luma-transfer-test.XXXXXXXX)
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -parse-as-library -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentQuotaReport,RemoteQuota,AccountBook,AccountSources,AccountMonitor,LiveQuota,QuotaProfile,AccountAutoSetup,OpenCodeVersion,DefaultClientSwitch,DefaultClientIdentity,ProviderUsage,CursorQuotaSession}.swift \
  Sources/DailyMac/{CPAImport,CPAImportPool,CPAManagedService,CPACompatibleUpstreams,CPAProviderPluginConfig,CPALocalAPI,CPARelease,GatewayMeter,GatewayTariff,GatewayPool,GatewayPoolOAuth,LocalGatewayProtocol}.swift \
  Tests/Smoke/AccountTransferSmoke.swift -o "$scratch/check"
"$scratch/check" "$@"
if [[ -n "${LUMA_QA_SSH_PYTHON:-}" ]]; then
  "$LUMA_QA_SSH_PYTHON" Tests/Smoke/RemoteQuotaSSH.py "$scratch/check" "$scratch" "${LUMA_QA_MAC_BINARY:-.build/debug/Luma}"
fi
