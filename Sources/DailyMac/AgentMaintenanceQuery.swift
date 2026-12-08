import Foundation

enum AgentMaintenanceQuery {
    static func worktrees(_ path: String) throws -> Data {
        guard path.hasPrefix("/"), !path.contains("\0") else { throw CocoaError(.fileReadInvalidFileName) }
        let report = try WorktreeAudit.inspect(project: URL(fileURLWithPath: path, isDirectory: true))
        // A repository may register worktrees outside the supplied path. Return aggregate
        // measurements for siblings without exposing their path, branch, SHA, or filenames.
        let rows: [[String: Any]] = report.trees.enumerated().map { index, tree in
            var row: [String: Any] = ["position": index + 1, "selected": tree.selected, "primary": tree.primary,
                                      "locked": tree.locked, "detached": tree.detached, "prunable": tree.prunable,
                                      "protectionCount": tree.protections.count,
                                      "reviewableCacheFiles": tree.caches.count,
                                      "reviewableCacheBytes": tree.caches.reduce(Int64(0)) { $0 + $1.allocatedBytes },
                                      "ignoredDirectories": tree.ignoredDirectories.count,
                                      "measuredDependencyBytes": tree.ignoredDirectories.reduce(Int64(0)) { $0 + $1.allocatedBytes },
                                      "partialDependencyEstimates": tree.ignoredDirectories.filter { !$0.complete }.count]
            if let value = tree.visibleWorkingDirectoryInUse { row["workingDirectoryInUse"] = value }
            if let value = tree.aheadOfUpstream { row["aheadOfLocalUpstream"] = value }
            if let value = tree.mergedIntoDefault { row["containedInLocalRemoteDefault"] = value }
            if let status = tree.status {
                row["status"] = ["staged": status.stagedEntries, "modified": status.modifiedEntries,
                                 "untracked": status.untrackedEntries, "ignored": status.ignoredEntries]
            }
            return row
        }
        return try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "partial": report.partial, "trees": rows,
                                                          "nextAction": "luma-workbench-tool://git-worktrees"], options: [.sortedKeys])
    }

    static func runCLI(_ args: [String]) -> Int32? {
        guard args.count >= 2, args[0] == "agent",
              ["review", "runtime", "worktrees", "account-advice", "project-growth"].contains(args[1]) else { return nil }
        let syntax = "agent review --json [--product ID] | agent runtime --json | agent worktrees --json --project /absolute/path | agent account-advice --json | agent project-growth --json --project /absolute/path [--days 1|7|30]"
        guard args.count >= 3, args[2] == "--json" else {
            FileHandle.standardError.write(Data((syntax + "\n").utf8)); return 2
        }
        do {
            let result: Data
            switch (args[1], args.count) {
            case ("review", 3): result = try MaintenanceReview.encode(MaintenanceReview.scan().report)
            case ("review", 5) where args[3] == "--product":
                result = try MaintenanceReview.encode(MaintenanceReview.scan(product: args[4]).report)
            case ("runtime", 3): result = try MaintenanceReview.encode(AgentRuntime.snapshot())
            case ("worktrees", 5) where args[3] == "--project": result = try worktrees(args[4])
            case ("project-growth", 5) where args[3] == "--project":
                result = try MaintenanceReview.encode(ProjectGrowthReport.read(project: args[4], days: 7))
            case ("project-growth", 7) where args[3] == "--project" && args[5] == "--days":
                result = try MaintenanceReview.encode(ProjectGrowthReport.read(project: args[4], days: Int(args[6]) ?? 0))
            case ("account-advice", 3): result = try AccountAdviceReport.read()
            default: FileHandle.standardError.write(Data((syntax + "\n").utf8)); return 2
            }
            FileHandle.standardOutput.write(result + Data([10])); return 0
        } catch {
            FileHandle.standardError.write(Data("无法读取维护数据，请检查产品 ID、项目位置或访问权限。\n".utf8)); return 2
        }
    }
}
