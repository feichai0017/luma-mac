import CoreFoundation
import Darwin
import Foundation

@main enum AgentCleanupHistorySmoke {
    static func main() throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let fm = FileManager.default
        let originals = root.appendingPathComponent("project/dist")
        let trash = root.appendingPathComponent("isolated-trash")
        let storage = root.appendingPathComponent("history")
        let journal = AgentCleanupJournal(directory: storage)
        for folder in [originals, trash] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let contents = Data("generated fixture".utf8)

        func reference(_ file: URL) -> NSURL {
            CFURLCreateFileReferenceURL(nil, file as CFURL, nil)!.takeRetainedValue() as NSURL
        }
        func expectError(_ text: String, _ body: () throws -> Void) {
            do { try body(); fatalError("Missing error: " + text) }
            catch { precondition(error.localizedDescription.contains(text), error.localizedDescription) }
        }
        @discardableResult func stage(_ name: String, directory: Bool = false) throws -> AgentCleanupEntry {
            let source = originals.appendingPathComponent(name)
            let moved = trash.appendingPathComponent(name + "-collision-suffix")
            if directory {
                try fm.createDirectory(at: source, withIntermediateDirectories: false)
                try contents.write(to: source.appendingPathComponent("entry"))
            } else { try contents.write(to: source) }
            let message = try journal.move(reference: reference(source), original: source, label: "Codex", bytes: 4096,
                                           trashRoot: trash) { _ in
                try fm.moveItem(at: source, to: moved)
                return moved
            }
            precondition(message.contains("可在清理记录中放回"))
            let entry = try journal.entries().first { $0.original.path == source.path }!
            precondition(entry.trash?.path == moved.path && entry.phase == .trashed)
            return entry
        }
        // Simulate a process exit between the file move and its final durable write.
        func overwrite(_ row: AgentCleanupEntry) throws {
            try JSONEncoder().encode(row).write(to: storage.appendingPathComponent(row.id.uuidString + ".json"), options: .atomic)
        }
        let a = try stage("vm.tar"), b = try stage("GPUCache", directory: true)
        let restarted = AgentCleanupJournal(directory: storage)
        try Data("keep same name".utf8).write(to: a.original)
        expectError("同名") { try restarted.restore(id: a.id) }
        let retained = try Data(contentsOf: a.original)
        precondition(retained == Data("keep same name".utf8))
        try restarted.restore(id: b.id)
        let restored = try Data(contentsOf: b.original.appendingPathComponent("entry"))
        precondition(restored == contents)
        try fm.removeItem(at: a.original)
        let parked = root.appendingPathComponent("parked")
        try fm.moveItem(at: originals, to: parked)
        try fm.createSymbolicLink(at: originals, withDestinationURL: parked)
        expectError("目录") { try restarted.restore(id: a.id) }
        try fm.removeItem(at: originals)
        try fm.createDirectory(at: originals, withIntermediateDirectories: false)
        expectError("原目录身份") { try restarted.restore(id: a.id) }
        try fm.removeItem(at: originals)
        try fm.moveItem(at: parked, to: originals)
        var pending = a
        pending.phase = .moving; pending.trash = nil; pending.trashParent = nil
        try overwrite(pending)
        let reconciled = try restarted.entries().first { $0.id == a.id }
        precondition(reconciled?.phase == .trashed)
        try restarted.restore(id: a.id)
        try restarted.restore(id: a.id)
        let row = try stage("experiment.iso")
        let displaced = trash.appendingPathComponent("displaced")
        try fm.moveItem(at: row.trash!, to: displaced)
        try Data("unrelated replacement".utf8).write(to: row.trash!)
        expectError("身份已变化") { try restarted.restore(id: row.id) }
        precondition(!fm.fileExists(atPath: row.original.path))
        try fm.removeItem(at: row.trash!)
        try fm.moveItem(at: displaced, to: row.trash!)
        var interrupted = row
        interrupted.phase = .restoring
        try overwrite(interrupted)
        try fm.moveItem(at: row.trash!, to: trash.appendingPathComponent(row.stageName))
        try restarted.restore(id: row.id)
        let all = try restarted.entries()
        precondition(all.count == 3 && all.allSatisfy { $0.phase == .restored })

        // A failed trash operation is not presented as a completed move.
        expectError("fixture failure") {
            _ = try journal.move(reference: reference(a.original), original: a.original, label: "test", bytes: 0,
                                 trashRoot: trash, mover: { _ in throw AgentCleanupIssue("fixture failure") })
        }
        let afterFailure = try journal.entries()
        precondition(afterFailure.count == 3)
        let corrupt = storage.appendingPathComponent(UUID().uuidString + ".json")
        try Data([1,2,3]).write(to: corrupt)
        let partial = try journal.history()
        precondition(partial.rows.count == 3 && partial.unreadable == 1)
        try fm.removeItem(at: corrupt)
        if CommandLine.arguments.count == 3 {
            let volume = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let home = volume.appendingPathComponent("sample-home")
            let cache = home.appendingPathComponent("Library/Application Support/Codex/GPUCache")
            let shader = cache.appendingPathComponent("generated-shader")
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            try contents.write(to: shader)
            for file in [shader, cache] {
                try fm.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -300_000)], ofItemAtPath: file.path)
            }
            let retention = AgentRetentionSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
            var scan = AgentArtifactScanner(home: home, retention: retention)
            scan.includeSystem = false; scan.activity = { AgentDesktopActivity() }
            let eligible = scan.artifacts(product: "codex").filter { $0.state == .selectable }
            guard eligible.count == 1, eligible[0].relativePath.hasSuffix("GPUCache") else {
                fatalError("Native fixture ineligible: " + scan.artifacts(product: "codex").map { $0.relativePath + ":" + $0.state.rawValue }.joined())
            }
            let moved = scan.recycle(eligible, journal: journal)
            guard moved.count == 1 && moved[0].moved else { fatalError("Native move: " + moved.map(\.message).joined()) }
            guard let entry = try journal.entries().first(where: { $0.original.path == cache.path }) else {
                fatalError("Missing native entry for " + cache.path)
            }
            guard let actual = entry.trash, entry.phase == .trashed else { fatalError("Missing system trash URL · \(moved[0].message) \(entry.trashRoot?.path ?? "unknown") · \(entry.trash?.path ?? "unknown result") · \(entry.item)") }
            guard actual.resolvingSymlinksInPath().path.hasPrefix(volume.resolvingSymlinksInPath().path + "/") else { fatalError("Trash belongs to a different volume") }
            var interruptedSystem = entry
            interruptedSystem.phase = .moving
            interruptedSystem.trash = nil
            interruptedSystem.trashParent = nil
            try overwrite(interruptedSystem)
            let resumedSystem = try journal.entries().first { $0.id == entry.id }
            guard resumedSystem?.phase == .trashed else {
                fatalError("Native reconciliation failed: " + (entry.trashRoot?.path ?? "no expected trash") + " · " + actual.path)
            }
            try AgentCleanupJournal(directory: storage).restore(id: entry.id)
            let real = try Data(contentsOf: shader)
            precondition(real == contents && !fm.fileExists(atPath: actual.path))
            print("PASS: native per-volume NSFileManager Trash URL, scanner journal and restart restore")
        }
        print("PASS: restart-safe undo, duplicate-name conflict, unchanged originals, synthetic Trash names, parent and item identity, symlinks and crash recovery")
    }
}
