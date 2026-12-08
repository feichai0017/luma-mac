import CoreFoundation
import Darwin
import Foundation

struct ArchivedSessions {
    enum Activity: Equatable { case idle, running, unknown }
    struct Item: Identifiable {
        let root: URL
        let relative: String
        let thread: UUID
        let stamp: CareStamp
        let parent: AgentCleanupIdentity
        let rootIdentity: AgentCleanupIdentity
        var id: URL { root.appendingPathComponent(relative) }
        var modified: Date { Date(timeIntervalSince1970: Double(stamp.mtime)) }
    }
    struct Report {
        var items: [Item] = []
        var partial = false
        var activity: Activity = .unknown
        var retained = false
    }
    let roots: () -> [URL]
    var activity: () -> Activity = Self.codexActivity
    var journal = AgentCleanupJournal.standard
    var retention = AgentRetentionSettings()

    // The supported Codex writers put the timestamp (optionally), type, then payload.id
    // first. Stop at that UUID; no transcript, prompts, instructions or path are decoded.
    private static func metadataMatches(_ fd: Int32, thread: UUID) -> Bool {
        var offset: off_t = 0
        func byte() -> UInt8? {
            guard offset < 256 else { return nil }
            var value: UInt8 = 0
            guard pread(fd, &value, 1, offset) == 1, value != 10, value != 13 else { return nil }
            offset += 1
            return value
        }
        func next() -> UInt8? {
            while let b = byte() { if b != 32 && b != 9 { return b } }
            return nil
        }
        func field(limit: Int, allowed: (UInt8) -> Bool) -> String? {
            guard next() == 34 else { return nil }
            var bytes: [UInt8] = []
            while let b = byte() {
                if b == 34 { return String(decoding: bytes, as: UTF8.self) }
                guard bytes.count < limit, allowed(b) else { return nil }
                bytes.append(b)
            }
            return nil
        }
        func word() -> String? { field(limit: 16) { (97...122).contains($0) || $0 == 95 } }
        guard next() == 123, let first = word(), next() == 58 else { return false }
        if first == "timestamp" {
            guard field(limit: 40, allowed: { (48...57).contains($0) || [43, 45, 46, 58, 84, 90].contains($0) }) != nil,
                  next() == 44, word() == "type", next() == 58 else { return false }
        } else if first != "type" { return false }
        guard word() == "session_meta", next() == 44, word() == "payload", next() == 58,
              next() == 123, word() == "id", next() == 58,
              let id = field(limit: 36, allowed: { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) || $0 == 45 }),
              UUID(uuidString: id) == thread, let delimiter = next() else { return false }
        return delimiter == 44 || (delimiter == 125 && next() == 125)
    }

    private static func rolloutID(_ name: String) -> UUID? {
        guard name.utf8.count == 70, name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { return nil }
        let content = name.dropFirst(8).dropLast(6)
        let date = Array(content.prefix(20).utf8)
        guard date.count == 20 else { return nil }
        for i in date.indices {
            switch i {
            case 4, 7, 13, 16, 19: guard date[i] == 45 else { return nil }
            case 10: guard date[i] == 84 else { return nil }
            default: guard (48...57).contains(date[i]) else { return nil }
            }
        }
        return UUID(uuidString: String(content.suffix(36)))
    }

    private static func privateFolder(_ fd: Int32) -> AgentCleanupIdentity? {
        var s = stat()
        guard fd >= 0, fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFDIR, s.st_uid == getuid(),
              s.st_mode & 0o022 == 0 else { return nil }
        return AgentCleanupIdentity(s)
    }

    private static func stamp(_ fd: Int32) -> CareStamp? {
        var node = stat()
        guard fd >= 0, fstat(fd, &node) == 0, node.st_uid == getuid(), node.st_mode & 0o022 == 0 else { return nil }
        let result = CareStamp(node)
        return result.isRegular && result.isOnline && result.links == 1 && result.size > 0 ? result : nil
    }

    private func validRoots() -> Set<URL> {
        Set(roots().compactMap { supplied -> URL? in
            guard supplied.isFileURL, supplied.lastPathComponent == "archived_sessions", let actual = CareFiles.canonical(supplied) else { return nil }
            let path = supplied.path
            let systemAlias = ["/tmp/", "/var/", "/etc/"].contains(where: { path.hasPrefix($0) }) && "/private" + path == actual.path
            guard (path == actual.path || systemAlias), CareLocality().location(actual) == .local else { return nil }
            return actual
        })
    }

    func scan() -> Report {
        var report = Report()
        report.activity = activity()
        report.retained = retention.retainedProducts().contains("codex")
        var visits = 0
        let deadline = ProcessInfo.processInfo.systemUptime + 3
        for root in validRoots().sorted(by: { $0.path < $1.path }) {
            let base = AgentArtifactFiles.openDir(root)
            guard base >= 0 else { report.partial = true; continue }
            defer { close(base) }
            guard let rootIdentity = Self.privateFolder(base) else { report.partial = true; continue }
            func visit(_ parentFD: Int32, _ parts: [String]) {
                guard let parent = Self.privateFolder(parentFD), let dir = fdopendir(dup(parentFD)) else { report.partial = true; return }
                defer { closedir(dir) }
                while true {
                    errno = 0
                    guard let entry = readdir(dir) else { if errno != 0 { report.partial = true }; break }
                    guard visits < 8000, report.items.count < 500, !Task.isCancelled,
                          ProcessInfo.processInfo.systemUptime < deadline else { report.partial = true; return }
                    visits += 1
                    var raw = entry.pointee.d_name
                    let name = withUnsafeBytes(of: &raw) { ptr in String(cString: ptr.baseAddress!.assumingMemoryBound(to: CChar.self)) }
                    if name.hasPrefix(".") { continue }
                    if parts.count < 3, name.utf8.count == (parts.isEmpty ? 4 : 2), name.utf8.allSatisfy({ (48...57).contains($0) }) {
                        let child = openat(parentFD, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                        if child >= 0 { visit(child, parts + [name]); close(child) }
                        continue
                    }
                    guard let id = Self.rolloutID(name) else { continue }
                    var node = stat()
                    guard fstatat(parentFD, name, &node, AT_SYMLINK_NOFOLLOW) == 0, node.st_mode & S_IFMT == S_IFREG,
                          node.st_flags & UInt32(SF_DATALESS) == 0 else { continue }
                    let fd = openat(parentFD, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
                    guard fd >= 0 else { report.partial = true; continue }
                    let relative = (parts + [name]).joined(separator: "/")
                    if let s = Self.stamp(fd), s == CareStamp(node), Self.metadataMatches(fd, thread: id) {
                        report.items.append(.init(root: root, relative: relative, thread: id, stamp: s, parent: parent, rootIdentity: rootIdentity))
                    }
                    close(fd)
                }
            }
            visit(base, [])
        }
        report.items.sort { $0.modified == $1.modified ? $0.id.path < $1.id.path : $0.modified > $1.modified }
        return report
    }

    func recycle(_ item: Item) throws -> String {
        guard activity() == .idle, validRoots().contains(item.root) else { throw CareFailure("Codex 正在运行、进程状态未知，或归档位置已变化") }
        let url = item.id
        guard let ref = CFURLCreateFileReferenceURL(nil, url as CFURL, nil)?.takeRetainedValue() else { throw CareFailure("无法核实归档身份") }
        var error: NSError?
        var result: Result<String, Error> = .failure(CareFailure("归档未移动"))
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forMoving, error: &error) { _ in
            result = Result {
                let parts = item.relative.split(separator: "/")
                guard let name = parts.last, parts.count <= 4, !parts.contains("."), !parts.contains(".."),
                      Self.rolloutID(String(name)) == item.thread, url.path == CareFiles.canonical(url)?.path,
                      CareLocality().location(url) == .local else { throw CareFailure("归档位置无法核实") }
                let root = AgentArtifactFiles.openDir(item.root)
                guard root >= 0 else { throw CareFailure("归档根目录已变化") }
                defer { close(root) }
                let parent = AgentArtifactFiles.openDir(item.root, components: Array(parts.dropLast()))
                guard parent >= 0 else { throw CareFailure("归档父目录已变化") }
                defer { close(parent) }
                guard Self.privateFolder(root) == item.rootIdentity, Self.privateFolder(parent) == item.parent,
                      Self.users(of: url) == [] else { throw CareFailure("归档目录已变化，或者文件被占用") }
                let fd = openat(parent, String(name), O_RDONLY | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC)
                guard fd >= 0 else { throw CareFailure("无法锁定归档文件") }
                defer { close(fd) }
                guard Self.stamp(fd) == item.stamp, Self.metadataMatches(fd, thread: item.thread) else { throw CareFailure("归档身份已变化") }
                return try retention.withMovePermission(for: "codex") {
                    try AgentArtifactScanner.recordMove(ref as NSURL, at: url, label: "Codex · 已归档会话", bytes: item.stamp.allocated, journal: journal) {
                        let currentRoot = AgentArtifactFiles.openDir(item.root), currentParent = AgentArtifactFiles.openDir(url.deletingLastPathComponent())
                        defer { if currentRoot >= 0 { close(currentRoot) }; if currentParent >= 0 { close(currentParent) } }
                        guard Self.privateFolder(currentRoot) == item.rootIdentity, Self.privateFolder(currentParent) == item.parent,
                              Self.stamp(fd) == item.stamp, activity() == .idle, let pids = Self.users(of: url), pids.isSubset(of: [getpid()]),
                              let location = CFURLCreateFilePathURL(nil, ref, nil)?.takeRetainedValue(),
                              CareFiles.canonical(location as URL)?.path == url.path,
                              CareStamp.read(url) == item.stamp else { throw CareFailure("归档身份、目录、占用或 Codex 状态已变化") }
                    }
                }
            }
        }
        if let error { throw error }
        return try result.get()
    }

    private static func users(of url: URL) -> Set<pid_t>? {
        var pids = [pid_t](repeating: 0, count: 32)
        let capacity = Int32(pids.count * MemoryLayout<pid_t>.size)
        let n = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, url.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &pids, capacity)
        guard n >= 0, n < capacity else { return nil }
        return Set(pids.prefix(Int(n) / MemoryLayout<pid_t>.size))
    }

    static func codexActivity() -> Activity {
        let uid = getuid(), stride = MemoryLayout<pid_t>.size
        let size = proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)
        guard size > 0, size < 4_000_000 else { return .unknown }
        var pids = [pid_t](repeating: 0, count: Int(size) / stride + 128)
        let capacity = Int32(pids.count * stride)
        let n = proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, capacity)
        guard n > 0, n < capacity else { return .unknown }
        var unknown = false, buffer = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(n) / stride) where pid > 0 {
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else {
                if kill(pid, 0) == 0 || errno != ESRCH { unknown = true }
                continue
            }
            let path = String(cString: buffer).lowercased()
            let name = (path as NSString).lastPathComponent
            if name == "codex" || name.hasPrefix("codex-") || path.contains("/codex.app/contents/")
                || path.contains("/codex beta.app/contents/") || path.contains("/@openai/codex/") { return .running }
        }
        return unknown ? .unknown : .idle
    }
}
