import Foundation
import Darwin
import CryptoKit

typealias AntigravityObservedAccount = UsageObservedIdentity

struct UsageObservedIdentity: Identifiable, Codable, Sendable, Equatable {
    let id: String
    var title: String
    var plan: String?
    var observedAt: Date
    var profileID: UUID?
}

/// Only the local UI and the explicitly enabled status-line command write here.
/// A read never creates a directory or changes the client’s files.
struct UsageOwnershipFiles {
    enum Issue: LocalizedError {
        case unavailable, malformed, changed, unsupported, full
        var errorDescription: String? {
            switch self {
            case .unavailable: return "本机用量归属记录暂时无法访问。"
            case .malformed: return "无法核对这份本机用量记录。"
            case .changed: return "会话计量或账号归属已更改，请刷新后重试。"
            case .unsupported: return "此来源或时段不支持会话归属。"
            case .full: return "本机归属记录已达到容量限制。"
            }
        }
    }
    let folder: URL
    init(home: URL) {
        folder = home.resolvingSymlinksInPath().appendingPathComponent("Library/Application Support/Luma/UsageOwnership", isDirectory: true)
    }
    init(folder: URL) { self.folder = folder }
    static func digest(_ parts: [String]) -> String {
        var hash = SHA256()
        for part in parts {
            hash.update(data: Data((String(part.utf8.count) + ":").utf8))
            hash.update(data: Data(part.utf8))
        }
        return Data(hash.finalize()).base64EncodedString()
    }
    func locked<T>(_ operation: () throws -> T) throws -> T {
        guard folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path else { throw Issue.unavailable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Issue.unavailable }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0,
              flock(fd, LOCK_EX) == 0 else { throw Issue.unavailable }
        return try operation()
    }
    func read<T: Decodable>(_ type: T.Type, _ name: String) throws -> T? {
        guard let bytes = try data(name) else { return nil }
        guard !bytes.isEmpty, let value = try? JSONDecoder().decode(type, from: bytes) else { throw Issue.malformed }
        return value
    }
    func data(_ name: String) throws -> Data? {
        let url = folder.appendingPathComponent(name)
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else { throw Issue.unavailable }
        let fd = open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { if errno == ENOENT { return nil }; throw Issue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var node = stat()
        guard fstat(fd, &node) == 0, node.st_uid == geteuid(), node.st_nlink == 1, node.st_mode & S_IFMT == S_IFREG,
              node.st_mode & 0o077 == 0, (0...8_388_608).contains(node.st_size) else { throw Issue.malformed }
        if node.st_size == 0 { return Data() }
        guard let bytes = try handle.read(upToCount: Int(node.st_size) + 1), bytes.count == node.st_size else { throw Issue.malformed }
        return bytes
    }
    func save<T: Encodable>(_ value: T, _ name: String) throws {
        let bytes = try JSONEncoder().encode(value)
        guard bytes.count <= 8_388_608 else { throw Issue.full }
        let temp = folder.appendingPathComponent(UUID().uuidString)
        let fd = open(temp.path, O_CREAT | O_WRONLY | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Issue.unavailable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); unlink(temp.path) }
        try handle.write(contentsOf: bytes)
        guard rename(temp.path, folder.appendingPathComponent(name).path) == 0 else { throw Issue.unavailable }
    }
}

enum AntigravityStatusEvidence {
    typealias Issue = UsageOwnershipFiles.Issue
    private static let name = "antigravity-status-v1.json"
    private struct Payload: Decodable {
        let product: String
        let email, plan_tier, conversation_id, session_id, agent_state: String?
    }
    struct Interval: Codable {
        let account: String
        let start: Date
        var end: Date
    }
    struct State: Codable {
        var salt = UUID().uuidString
        var accounts: [String: AntigravityObservedAccount] = [:]
        var current: String?
        var lastSession: String?
        var lastAt: Date?
        var intervals: [String: [Interval]] = [:]
        func sessionDigest(_ value: String) -> String {
            UsageOwnershipFiles.digest([salt, "conversation", value.lowercased()])
        }
        func observed(session: String, at: Date) -> String? {
            guard let rows = intervals[sessionDigest(session)] else { return nil }
            // Intervals are appended in receipt order. Do not infer ownership
            // before the first observation or after the last one.
            return rows.last { $0.start <= at && at <= $0.end && $0.start < $0.end }?.account
        }
    }
    static func load(home: URL) throws -> State {
        try UsageOwnershipFiles(home: home).read(State.self, name) ?? State()
    }
    static func current(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> AntigravityObservedAccount? {
        let state = try load(home: home)
        return state.current.flatMap { state.accounts[$0] }
    }
    /// Detaching ends the current observation even if the same account
    /// reconnects within the 120-second attribution window.
    static func disconnect(home: URL) throws {
        let files = UsageOwnershipFiles(home: home)
        try files.locked {
            guard var state = try files.read(State.self, name) else { return }
            state.current = nil
            state.lastSession = nil
            state.lastAt = Date()
            try files.save(state, name)
        }
    }

    static func clear(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let files = UsageOwnershipFiles(home: home)
        try files.locked {
            guard unlink(files.folder.appendingPathComponent(name).path) == 0 || errno == ENOENT else { throw Issue.unavailable }
        }
    }
    private static func identity(_ raw: String?) -> (address: String, title: String)? {
        guard let raw, raw.utf8.count <= 254,
              raw.range(of: #"\A[A-Za-z0-9.!#$%&'*+/=?^_{}|~-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+\z"#, options: .regularExpression) != nil else { return nil }
        let email = raw.lowercased()
        let parts = email.split(separator: "@")
        return (email, String(parts[0].prefix(1)) + "•••@" + String(parts[1].prefix(1)) + "•••")
    }
    private static func plan(_ raw: String?) -> String? {
        guard let raw, raw.utf8.count <= 40,
              raw.range(of: #"\A[A-Za-z][A-Za-z0-9 _+-]*\z"#, options: .regularExpression) != nil else { return nil }
        return raw
    }

    @discardableResult
    static func capture(_ data: Data, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        at: Date = Date(), stillEnabled: () throws -> Bool = { true }) throws -> AntigravityObservedAccount? {
        guard data.count <= 512 * 1024, let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.product == "antigravity" else { throw Issue.malformed }
        let files = UsageOwnershipFiles(home: home)
        return try files.locked {
            guard try stillEnabled() else { throw Issue.changed }
            var state = try load(home: home)
            if let latest = state.lastAt, at < latest {
                // Concurrent hook processes can finish out of order. A delayed
                // switch invalidates any interval spanning that observation.
                state.lastSession = nil
                state.intervals = state.intervals.compactMapValues { rows in
                    let kept = rows.filter { $0.end < at }
                    return kept.isEmpty ? nil : kept
                }
                try files.save(state, name)
                throw Issue.changed
            }
            guard !["authenticating","error"].contains(payload.agent_state ?? ""), let identity = identity(payload.email) else {
                state.current = nil; state.lastSession = nil; state.lastAt = at
                try files.save(state, name)
                return nil
            }
            let id = UsageOwnershipFiles.digest([state.salt, "account", identity.address])
            guard state.accounts[id] != nil || state.accounts.count < 64 else { throw Issue.full }
            let account = AntigravityObservedAccount(id: id, title: identity.title + " · " + id.prefix(5), plan: plan(payload.plan_tier),
                                                     observedAt: at, profileID: state.accounts[id]?.profileID)
            let ids = Set([payload.conversation_id, payload.session_id].compactMap { $0?.lowercased() }.filter { !$0.isEmpty })
            let session = ids.count == 1 ? ids.first.flatMap { UUID(uuidString: $0) }.map { state.sessionDigest($0.uuidString) } : nil
            if let session, let previous = state.lastAt, state.current == id, state.lastSession == session,
               at > previous, at.timeIntervalSince(previous) <= 120 {
                var rows = state.intervals[session] ?? []
                if let last = rows.last, last.account == id, last.end == previous {
                    rows[rows.count - 1].end = at
                } else {
                    rows.append(.init(account: id, start: previous, end: at))
                }
                state.intervals[session] = rows
            }
            if state.intervals.count > 2500 || state.intervals.values.reduce(0, { $0 + $1.count }) > 16000 {
                let cutoff = at.addingTimeInterval(-32 * 86400)
                state.intervals = state.intervals.compactMapValues { rows in
                    let kept = rows.filter { $0.end >= cutoff }
                    return kept.isEmpty ? nil : kept
                }
                guard state.intervals.count <= 2500, state.intervals.values.reduce(0, { $0 + $1.count }) <= 16000 else { throw Issue.full }
            }
            state.current = id; state.accounts[id] = account; state.lastSession = session; state.lastAt = at
            try files.save(state, name)
            return account
        }
    }
    static func link(_ id: String, to profile: UUID?, expected: UUID?, allowed: Set<UUID>, home: URL) throws {
        let files = UsageOwnershipFiles(home: home)
        try files.locked {
            var state = try load(home: home)
            guard var identity = state.accounts[id], identity.profileID.flatMap({ allowed.contains($0) ? $0 : nil }) == expected,
                  (expected == nil) != (profile == nil) else { throw Issue.changed }
            if let profile {
                guard allowed.contains(profile), !state.accounts.values.contains(where: { $0.profileID == profile }) else { throw Issue.changed }
            }
            identity.profileID = profile
            state.accounts[id] = identity
            try files.save(state, name)
        }
    }
}
