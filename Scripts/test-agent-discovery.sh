#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scratch="$(mktemp -d /private/tmp/luma-agent-discovery.XXXXXXXX)"
trap 'rm -rf -- "$scratch"' EXIT
xcrun swiftc -swift-version 5 -module-cache-path "$scratch/modules" \
    Sources/DailyMac/{AgentAccountAttachments,HarnessAutoSetup,HarnessDesktopSetup,AntigravityStatusLine,SessionLibrary,AgentClientConfig,AgentToolCatalog,MCPAutoSetupJSON,MCPAutoSetup,HarnessStatusEvidence,AntigravityStatusEvidence,AntigravityNativeQuota,AgentDiscoveryMonitor,AgentConnectionStatus,AgentDiscoveryInventory,AgentArtifactsCatalog,AccountAutoSetup,DefaultClientSwitch,DefaultClientIdentity,OpenCodeVersion,AccountBook,AccountSources,AccountLocalQuota,AccountMonitor,LiveQuota,QuotaProfile,ProviderUsage,CursorQuotaSession}.swift \
    Tests/Smoke/{AgentDiscoverySmoke,AgentAttachmentSmoke}.swift -o "$scratch/test"
"$scratch/test"
