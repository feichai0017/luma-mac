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
        func rejected(_ body: () throws -> Void) {
            do { try body(); preconditionFailure("Unsafe proposal accepted") } catch {}
        }
        let deps = linked.appendingPathComponent("node_modules")
        let js = deps.appendingPathComponent("fixture/index.js")
        let proposal = try WorktreeAudit.preview(project: root, tree: tree(), removal: .dependencies("node_modules"))
        rejected { _ = try WorktreeAudit.preview(project: root, tree: tree(), removal: .checkout) }
        let openFile = try FileHandle(forReadingFrom: js)
        rejected { _ = try WorktreeAudit.preview(project: root, tree: tree(), removal: .dependencies("node_modules")) }
        try openFile.close()
        let change = deps.appendingPathComponent("fresh")
        try Data("changed".utf8).write(to: change)
        rejected { try WorktreeAudit.recheck(proposal) }
        try fm.removeItem(at: change)

        if CommandLine.arguments.last == "--native-volume" {
            let jsBytes = try Data(contentsOf: js)
            let dependencies = try WorktreeAudit.preview(project: root, tree: tree(), removal: .dependencies("node_modules"))
            FileHandle.standardError.write(Data("Testing dependency move\n".utf8))
            _ = try WorktreeAudit.recycleDependencies(dependencies, journal: journal)
            precondition(!fm.fileExists(atPath: deps.path))
            let receipts = try journal.entries()
            let entry = receipts.first { $0.original.path == deps.path }!
            precondition(entry.phase == .trashed)
            try journal.restore(id: entry.id)
            let restoredJS = try Data(contentsOf: js)
            precondition(restoredJS == jsBytes)
            let restoredLink = try fm.destinationOfSymbolicLink(atPath: deps.appendingPathComponent("external-link").path)
            precondition(restoredLink == sandbox.path)
        }
        try fm.removeItem(at: deps)
        try fm.removeItem(at: linked.appendingPathComponent("__pycache__"))
        let cleanTree = try tree()
        precondition(cleanTree.canRetire)
        let emptyFolder = linked.appendingPathComponent("empty-user-folder")
        try fm.createDirectory(at: emptyFolder, withIntermediateDirectories: false)
        rejected { _ = try WorktreeAudit.preview(project: root, tree: cleanTree, removal: .checkout) }
        try fm.removeItem(at: emptyFolder)
        let whole = try WorktreeAudit.preview(project: root, tree: tree(), removal: .checkout)
        if CommandLine.arguments.last == "--native-volume" {
            let store = WorktreeRetirements(directory: sandbox.appendingPathComponent("retirements"))
            let prior = try Data(contentsOf: source)
            FileHandle.standardError.write(Data("Testing paired worktree move\n".utf8))
            let ticket = try store.retire(whole)
            precondition(!fm.fileExists(atPath: linked.path))
            let retired = try WorktreeAudit.inspect(project: root)
            precondition(retired.trees.count == 1 && retired.trees[0].primary)
            let reopened = WorktreeRetirements(directory: store.directory)
            let pending = try reopened.pending(project: root)
            precondition(pending.count == 1 && pending.first?.id == ticket.id)
            try fm.createDirectory(at: linked, withIntermediateDirectories: false)
            rejected { try reopened.restore(ticket, project: root) }
            try fm.removeItem(at: linked)
            let runner = WorktreeAuditGit(deadline: ProcessInfo.processInfo.systemUptime + 15)
            let checkout = sandbox.appendingPathComponent("other-branch-owner")
            _ = try runner.output(["-C", root.path, "worktree", "add", "--", checkout.path, "task"])
            rejected { try reopened.restore(ticket, project: root) }
            _ = try runner.output(["-C", root.path, "worktree", "remove", "--", checkout.path])
            try reopened.restore(ticket, project: root)
            try reopened.restore(ticket, project: root)
            let restored = try tree()
            let restoredBytes = try Data(contentsOf: source)
            precondition(restored.branch == "task" && restored.status?.hasWork == false && restoredBytes == prior)
            let pendingAfter = try reopened.pending(project: root)
            precondition(pendingAfter.isEmpty)
            // Re-create the durable state left by an unexpected exit after moving only the admin directory.
            let interrupted = try WorktreeAudit.preview(project: root, tree: restored, removal: .checkout)
            let half = WorktreeRetirements.Ticket(id: UUID(), common: interrupted.common, repository: ticket.repository,
                checkout: interrupted.checkout, treeIdentity: interrupted.content.id, admin: interrupted.admin,
                adminIdentity: interrupted.registration.id, head: interrupted.head, branch: interrupted.branch, date: Date())
            try JSONEncoder().encode(half).write(to: store.directory.appendingPathComponent(half.id.uuidString + ".json"), options: .atomic)
            let pair = AgentCleanupJournal(directory: store.directory.appendingPathComponent(half.id.uuidString))
            _ = try WorktreeAudit.moveDirectory(interrupted.admin, label: "test Git registration",
                expected: interrupted.registration, journal: pair) {}
            precondition(fm.fileExists(atPath: linked.path))
            try reopened.restore(half, project: root)
            let recovered = try tree()
            precondition(recovered.branch == "task" && recovered.status?.hasWork == false)
            print("PASS real system Trash: dependency symlink, Git checkout and registration restored, occupied path and branch protected, interrupted first move recovered")
        }
        print("Worktree audit smoke passed")
    }
}
