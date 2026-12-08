import Darwin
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
                                      "canReviewWorktreeRetirement": tree.canRetire,
                                      "dependencyPreflightCount": tree.protections.isEmpty ? tree.ignoredDirectories.filter { $0.relative.split(separator: "/").last == "node_modules" }.count : 0,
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

    /// Return the last facts persisted in the native journal. Querying a receipt does
    /// not reconcile or mutate the journal, open Trash, or disclose any file path.
    static func cleanupResult(revision: String, journal: AgentCleanupJournal = .standard) throws -> Data {
        guard MaintenanceReviewLink.validRevision(revision) else { throw CocoaError(.fileReadInvalidFileName) }
        var counts: [String: Int] = [:]
        var partial = false
        let fd = AgentArtifactFiles.openDir(journal.directory)
        if fd < 0 {
            guard errno == ENOENT else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } else {
            guard let stream = fdopendir(fd) else { close(fd); throw POSIXError(.EIO) }
            defer { closedir(stream) }
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            var visited = 0
            while true {
                errno = 0
                guard let entry = readdir(stream) else { partial = partial || errno != 0; break }
                visited += 1
                guard visited <= 10_000, ProcessInfo.processInfo.systemUptime < deadline else { partial = true; break }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                    String(validatingCString: $0.baseAddress!.assumingMemoryBound(to: CChar.self))
                }
                guard let name, name.hasSuffix(".json"), let id = UUID(uuidString: String(name.dropLast(5))) else { continue }
                guard let record = recordedEntry(in: fd, name: name), record.id == id else { partial = true; continue }
                if record.reviewRevision == revision { counts[record.phase.rawValue, default: 0] += 1 }
            }
        }
        return try JSONSerialization.data(withJSONObject: ["revision": revision, "recordedItems": counts.values.reduce(0, +),
                                                          "recordedPhases": counts, "partial": partial], options: .sortedKeys)
    }

    private static func recordedEntry(in directory: Int32, name: String) -> AgentCleanupEntry? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var node = stat()
        guard fstat(fd, &node) == 0, node.st_mode & S_IFMT == S_IFREG, node.st_uid == getuid(),
              (1...65_536).contains(node.st_size), let data = try? handle.read(upToCount: 65_537),
              data.count == node.st_size else { return nil }
        return try? JSONDecoder().decode(AgentCleanupEntry.self, from: data)
    }

    static func runCLI(_ args: [String]) -> Int32? {
        guard args.count >= 2, args[0] == "agent",
              ["review", "runtime", "worktrees", "account-advice", "project-growth", "cleanup-result"].contains(args[1]) else { return nil }
        let syntax = "agent review --json [--product ID] | agent runtime --json | agent worktrees --json --project /absolute/path | agent cleanup-result --json --revision ID | agent account-advice --json | agent project-growth --json --project /absolute/path [--days 1|7|30]"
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
            case ("cleanup-result", 5) where args[3] == "--revision": result = try cleanupResult(revision: args[4])
            case ("account-advice", 3): result = try AccountAdviceReport.read()
            default: FileHandle.standardError.write(Data((syntax + "\n").utf8)); return 2
            }
            FileHandle.standardOutput.write(result + Data([10])); return 0
        } catch {
            FileHandle.standardError.write(Data("无法读取维护数据，请检查产品 ID、项目位置或访问权限。\n".utf8)); return 2
        }
    }
}
