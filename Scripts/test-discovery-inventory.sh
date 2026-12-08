#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-discovery-inventory.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -module-cache-path "$scratch/modules" \
  Sources/DailyMac/{AgentDiscoveryInventory,AgentArtifactsCatalog,OpenCodeVersion,AccountAutoSetup,DefaultClientSwitch,DefaultClientIdentity,LiveQuota,QuotaProfile,AccountSources,AccountLocalQuota,AccountBook,AccountMonitor,ProviderUsage,CursorQuotaSession}.swift \
  Tests/Smoke/DiscoveryInventorySmoke.swift -o "$scratch/check"
if [[ -n ${OPENCODE_V2_BIN:-} ]]; then
  /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))(allow network* (local unix-socket))(deny mach-lookup (global-name "com.apple.securityd"))' "$scratch/check" "$scratch/fixture"
else
  "$scratch/check" "$scratch/fixture"
fi
