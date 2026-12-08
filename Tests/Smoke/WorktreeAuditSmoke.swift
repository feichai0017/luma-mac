import Foundation

@main struct WorktreeAuditSmoke {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let linked = URL(fileURLWithPath: CommandLine.arguments[2])
        let sandbox = URL(fileURLWithPath: CommandLine.arguments[3])
        let fm = FileManager.default

        func git(_ args: String...) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            p.arguments = ["-C", linked.path] + args
            try p.run(); p.waitUntilExit()
            precondition(p.terminationStatus == 0)
        }
        func tree() throws -> WorktreeAudit.Tree {
            let report = try WorktreeAudit.inspect(project: root)
            precondition(report.trees.count == 2)
            precondition(report.trees[0].primary && report.trees[0].selected && report.trees[0].caches.isEmpty)
            return report.trees[1]
        }
        let clean = try tree()
        precondition(clean.status?.ignoredEntries == 2 && clean.status?.hasWork == false, "status: \(clean)")
        precondition(clean.mergedIntoDefault == true && clean.aheadOfUpstream == 0)
        precondition(clean.caches.count == 1, "caches: \(clean)")
        let usage = clean.ignoredDirectories.first!
        precondition(usage.relative == "node_modules" && usage.fileCount == 1 && usage.allocatedBytes >= 32_768)
        let bytecode = clean.caches[0]
        let content = try JSONEncoder().encode(clean)
        precondition(!String(decoding: content, as: UTF8.self).contains("inode"))
        let fromLinked = try WorktreeAudit.inspect(project: linked)
        precondition(fromLinked.trees[1].selected && fromLinked.trees[1].caches.isEmpty)

        let active = Process()
        active.executableURL = URL(fileURLWithPath: "/bin/sleep"); active.arguments = ["60"]; active.currentDirectoryURL = linked
        try active.run()
        let occupied = try tree()
        active.terminate(); active.waitUntilExit()
        precondition(occupied.visibleWorkingDirectoryInUse == true && occupied.caches.isEmpty)

        try git("worktree", "lock", linked.path)
        let locked = try tree()
        precondition(locked.locked && locked.caches.isEmpty)
        try git("worktree", "unlock", linked.path)
        let source = linked.appendingPathComponent("main.py")
        try Data("x = 43\n".utf8).write(to: source)
        try git("add", "main.py")
        try Data("x = 44\n".utf8).write(to: source)
        let unknown = linked.appendingPathComponent("additional.txt")
        try Data("retain".utf8).write(to: unknown)
        let changed = try tree()
        precondition(changed.status?.stagedEntries == 1 && changed.status?.modifiedEntries == 1 && changed.status?.untrackedEntries == 1)
        precondition(changed.caches.isEmpty)
        var moved = false
        do {
            _ = try WorktreeAudit.recycle(project: root, tree: clean, cache: bytecode) { _, _ in moved = true; return "" }
            fatalError("stale scan accepted")
        } catch { precondition(!moved) }
        try git("commit", "-qm", "new")
        let ahead = try tree()
        precondition(ahead.aheadOfUpstream == 1 && ahead.mergedIntoDefault == false)
        try git("switch", "-q", "--detach", "--discard-changes", "origin/main")
        let detached = try tree()
        precondition(detached.detached && detached.caches.isEmpty)
        try git("branch", "-f", "task", "origin/main")
        try git("switch", "-q", "task")
        try fm.removeItem(at: unknown)

        // A repository filter command must never run as a consequence of inspection.
        let marker = sandbox.appendingPathComponent("filter-was-run")
        let attributes = linked.appendingPathComponent(".gitattributes")
        try Data("main.py filter=evil\n".utf8).write(to: attributes)
        try Data("x = 45\n".utf8).write(to: source)
        try git("config", "filter.evil.clean", "touch '" + marker.path + "'")
        let custom = try tree()
        precondition(custom.status == nil && custom.caches.isEmpty && !fm.fileExists(atPath: marker.path))
        try git("config", "--unset", "filter.evil.clean")

        try fm.removeItem(at: attributes)
        try git("restore", "main.py")
        let ready = try tree()
        precondition(ready.caches.count == 1, "\(ready)")
        let trash = sandbox.appendingPathComponent("simulated-trash.pyc")
        let journal = AgentCleanupJournal(directory: sandbox.appendingPathComponent("journal"))
        _ = try WorktreeAudit.recycle(project: root, tree: ready, cache: ready.caches[0]) { reference, verified in
            try journal.move(reference: reference, original: verified, label: "fixture", bytes: bytecode.allocatedBytes,
                             trashRoot: sandbox) { _ in
                try fm.moveItem(at: verified, to: trash)
                return trash
            }
        }
        precondition(fm.fileExists(atPath: trash.path) && fm.fileExists(atPath: source.path))
        let after = try tree()
        precondition(after.caches.isEmpty)
        let log = try journal.entries()
        precondition(log.count == 1 && log[0].phase == .trashed)
        try journal.restore(id: log[0].id)
        precondition(fm.fileExists(atPath: linked.appendingPathComponent(bytecode.relative).path))
        print("Worktree audit smoke passed")
    }
}
