import Darwin
import Foundation

@main
struct ArchivedSessionsSmoke {
    final class TestPreferences: UserDefaults {
        private var flags: [String: Bool] = [:]
        override func set(_ value: Bool, forKey key: String) { flags[key] = value }
        override func bool(forKey key: String) -> Bool { flags[key] ?? false }
        override func removeObject(forKey key: String) { flags.removeValue(forKey: key) }
        override func synchronize() -> Bool { true }
    }
    struct Failure: Error { let line: Int }
    static func check(_ value: @autoclosure () throws -> Bool, line: Int = #line) throws {
        guard try value() else { throw Failure(line: line) }
    }
    static func refused(_ work: () throws -> Void, line: Int = #line) throws {
        do { try work() } catch { return }
        throw Failure(line: line)
    }
    static func main() throws {
        guard CommandLine.arguments.count == 3 else { throw Failure(line: #line) }
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let archive = root.appendingPathComponent("archived_sessions")
        let fm = FileManager.default
        try fm.createDirectory(at: archive, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let retention = AgentRetentionSettings(defaults: TestPreferences())
        let journal = AgentCleanupJournal(directory: root.appendingPathComponent("journal"))
        var active = ArchivedSessions.Activity.idle
        let service = ArchivedSessions(roots: { [archive] }, activity: { active }, journal: journal, retention: retention)
        func document(_ id: UUID) -> Data {
            Data(("{\"timestamp\":\"2026-12-08T00:00:00Z\",\"type\":\"session_meta\",\"payload\":{\"id\":\"" + id.uuidString + "\"}}\n" + "PRIVATE-BODY-NOT-JSON\n").utf8)
        }
        func path(_ id: UUID, at folder: URL) -> URL {
            folder.appendingPathComponent("rollout-2026-12-08T00-00-00-" + id.uuidString.lowercased() + ".jsonl")
        }
        func make(_ id: UUID = UUID(), in folder: URL, as data: Data? = nil) throws -> URL {
            let u = path(id, at: folder)
            try (data ?? document(id)).write(to: u)
            return u
        }
        let eligible = try make(in: archive)
        let invalid = try make(in: archive, as: Data("{\"type\":\"response_item\",\"payload\":{\"content\":\"SENSITIVE\"}}\n".utf8))
        let wrong = try make(in: archive, as: document(UUID()))
        let truncatedID = UUID()
        _ = try make(truncatedID, in: archive, as: Data(("{\"type\":\"session_meta\",\"payload\":{\"id\":\"" + truncatedID.uuidString + "\"").utf8))
        let linkedID = UUID()
        let outside = try make(linkedID, in: root)
        try fm.createSymbolicLink(at: path(linkedID, at: archive), withDestinationURL: outside)
        let hardID = UUID()
        try fm.linkItem(at: try make(hardID, in: root), to: path(hardID, at: archive))
        let activeRoot = root.appendingPathComponent("sessions")
        try fm.createDirectory(at: activeRoot, withIntermediateDirectories: true)
        _ = try make(in: activeRoot)
        try fm.createSymbolicLink(at: archive.appendingPathComponent("2026"), withDestinationURL: activeRoot)
        let report = service.scan()
        try check(report.items.count == 1 && report.items[0].id.path == eligible.path)
        let item = report.items[0]
        active = .running
        try refused { _ = try service.recycle(item) }
        active = .unknown
        try refused { _ = try service.recycle(item) }
        active = .idle
        let handle = try FileHandle(forReadingFrom: eligible)
        try refused { _ = try service.recycle(item) }
        try handle.close()
        try check(retention.setRetained(true, product: "codex"))
        try refused { _ = try service.recycle(item) }
        try check(retention.setRetained(false, product: "codex"))
        let old = root.appendingPathComponent("original")
        try fm.moveItem(at: eligible, to: old)
        try document(item.thread).write(to: eligible)
        try refused { _ = try service.recycle(item) }
        try check(fm.fileExists(atPath: eligible.path) && fm.fileExists(atPath: invalid.path) && fm.fileExists(atPath: wrong.path))
        if CommandLine.arguments[2] == "--native-volume" {
            let fresh = service.scan()
            try check(fresh.items.count == 1)
            let fingerprint = try Data(contentsOf: eligible)
            _ = try service.recycle(fresh.items[0])
            guard let record = try journal.history().rows.first, let destination = record.trash,
                  record.phase == .trashed, !fm.fileExists(atPath: eligible.path) else { throw Failure(line: #line) }
            try check(try Data(contentsOf: destination) == fingerprint)
            try journal.restore(id: record.id)
            try check(try Data(contentsOf: eligible) == fingerprint)
            print("PASS native system Trash and exact journal restore on isolated test volume")
        }
        print("PASS Codex rollout UUID and location checks, protected roots, occupancy, changed file, retention, running/unknown client")
    }
}
