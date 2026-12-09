#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
scratch="$(mktemp -d "$PWD/.build/luma-scale.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
cat > "$scratch/main.swift" <<'SWIFT'
import Foundation
@main struct Fixture {
    static func main() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.resolvingSymlinksInPath()
        guard CommandLine.arguments.count == 3,
              home.path == URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath().path else {
            throw CocoaError(.fileReadNoPermission)
        }
        if CommandLine.arguments[1] == "index" {
            let result = SessionLibrary.scan(home: home)
            print("\(result.inspectedEntries) \(result.limited)")
        } else { exit(await AgentBridge.run()) }
    }
}
SWIFT
swiftc -O -parse-as-library -module-cache-path "$scratch/modules" Sources/DailyMac/{AgentBridge,AgentActivityQuery,GatewayUsageReport,AgentConnectionStatus,AgentMaintenanceQuery,AgentMaintenancePrompts,ProjectGrowthReport,GrowthHistory,GrowthSnapshot,MaintenanceReview,AgentRuntime,AgentRuntimeTiming,WorktreeAudit,WorktreeAuditGit,WorktreeAuditCache,WorktreeAuditRetirement,CareFiles,AgentRetentionSettings,MaintenanceRule,MaintenanceRuleStore,OpenCodeSessions,AccountAdvice,AccountAdviceReport,AccountBook,AccountMonitor,AccountSources,AccountAutoSetup,DefaultClientSwitch,DefaultClientIdentity,ProviderUsage,CursorQuotaSession,LiveQuota,OpenCodeVersion,QuotaProfile,AgentQuotaReport,AgentArtifacts,AgentCleanupJournal,AgentArtifactsFiles,AgentArtifactsCatalog,CallActivity,SessionLibrary,UsageAnalytics,UsageSessionAttribution,AntigravityStatusEvidence,HarnessStatusEvidence,UsageAgentSources,UsageAntigravityEvents,UsageHarnessEvents,UsageLogReader,UsageOpenCode,UsageSQLite,ProjectCost,GatewayTariff,GatewayPool,GatewayPoolOAuth,GatewayMeter,LocalGatewayProtocol}.swift "$scratch/main.swift" -o "$scratch/check"
python3 Tests/Smoke/AgentScaleSmoke.py "$scratch/check" "$scratch/home"
