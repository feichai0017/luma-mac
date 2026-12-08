import CoreFoundation
import Darwin
import Foundation

struct AgentCleanupIdentity: Codable, Equatable {
    let device: dev_t
    let inode: ino_t
    let birthSeconds: Int
    let birthNanos: Int
    let type: mode_t

    init(_ node: stat) {
        device = node.st_dev
        inode = node.st_ino
        birthSeconds = node.st_birthtimespec.tv_sec
        birthNanos = node.st_birthtimespec.tv_nsec
        type = node.st_mode & S_IFMT
    }
}

struct AgentCleanupEntry: Identifiable, Codable {
    enum Phase: String, Codable { case moving, trashed, restoring, restored, unchanged }
    let id: UUID
    let date: Date
    let label: String
    let bytes: Int64
    let original: URL
    let item: AgentCleanupIdentity
    let originalParent: AgentCleanupIdentity
    let reference: String
    let trashRoot: URL?
    var trash: URL?
    var trashParent: AgentCleanupIdentity?
    var phase: Phase
    var reviewRevision: String?

    var stageName: String { "Luma-Recovery-" + id.uuidString }
}

struct AgentCleanupIssue: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

struct AgentCleanupJournal {
    static let standard = Self(directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Luma/AgentCleanup", isDirectory: true))
    let directory: URL
    private(set) var reviewRevision: String? = nil

    func tagged(_ revision: String) -> Self {
        var copy = self
        copy.reviewRevision = revision
        return copy
    }
    private let fm = FileManager.default

    private func path(for id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    private func withLock<T>(_ action: () throws -> T) throws -> T {
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.appendingPathComponent("journal.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw AgentCleanupIssue("清理记录目录不可写") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw AgentCleanupIssue("无法锁定清理记录") }
        return try action()
    }

    private func save(_ entry: AgentCleanupEntry) throws {
        try JSONEncoder().encode(entry).write(to: path(for: entry.id), options: .atomic)
    }

    private func read(_ id: UUID) throws -> AgentCleanupEntry {
        let row = try JSONDecoder().decode(AgentCleanupEntry.self, from: Data(contentsOf: path(for: id)))
        guard row.id == id else { throw AgentCleanupIssue("清理记录身份不一致") }
        return row
    }

    // Traverse every component with O_NOFOLLOW. Keep these descriptors open
    // through restore so a renamed or replaced directory cannot redirect it.
    private func systemPath(_ url: URL) -> String {
        // Foundation file-reference URLs may present /private/tmp or /private/var
        // via macOS's public root aliases, even for a physical input pathname.
        let path = url.path
        for prefix in ["/tmp", "/var", "/etc"] where path == prefix || path.hasPrefix(prefix + "/") {
            return "/private" + path
        }
        return path
    }

    private func openDirectory(_ url: URL) throws -> Int32 {
        guard url.isFileURL, url.path.hasPrefix("/") else { throw AgentCleanupIssue("目录路径无效") }
        var fd = open("/", O_SEARCH | O_CLOEXEC)
        guard fd >= 0 else { throw POSIXError(.EACCES) }
        for part in systemPath(url).split(separator: "/") {
            guard part != ".", part != ".." else { close(fd); throw AgentCleanupIssue("目录路径无效") }
            let next = openat(fd, String(part), O_SEARCH | O_NOFOLLOW | O_CLOEXEC)
            let failure = errno
            close(fd)
            guard next >= 0 else { throw AgentCleanupIssue("目录已移走、无法访问或已被符号链接替换：" + part + " · " + String(cString: strerror(failure))) }
            fd = next
        }
        return fd
    }

    private func identity(_ fd: Int32) throws -> AgentCleanupIdentity {
        var node = stat()
        guard fstat(fd, &node) == 0 else { throw AgentCleanupIssue("无法读取目录身份") }
        return AgentCleanupIdentity(node)
    }

    private func child(_ fd: Int32, _ name: String) -> AgentCleanupIdentity? {
        var node = stat()
        guard !name.isEmpty, name != ".", name != "..", !name.contains("/"),
              fstatat(fd, name, &node, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return AgentCleanupIdentity(node)
    }

    private func matches(_ url: URL, _ item: AgentCleanupIdentity) -> Bool {
        guard let fd = try? openDirectory(url.deletingLastPathComponent()) else { return false }
        defer { close(fd) }
        return child(fd, url.lastPathComponent) == item
    }

    private func referencedLocation(_ value: String) -> URL? {
        guard value.hasPrefix("file:///.file/id="), let ref = URL(string: value),
              let path = CFURLCreateFilePathURL(nil, ref as CFURL, nil)?.takeRetainedValue() else { return nil }
        return (path as URL).standardizedFileURL
    }

    // A pending move may already have happened if the process exited between
    // the system move and saving its result. Resolve that exact file reference
    // only inside the trash directory chosen by the system for the source.
    private func reconcile(_ entry: inout AgentCleanupEntry) {
        if (entry.phase == .restoring || entry.phase == .trashed), matches(entry.original, entry.item) {
            entry.phase = .restored
            return
        }
        if entry.phase == .moving, matches(entry.original, entry.item) {
            entry.phase = .unchanged
            return
        }
        guard entry.phase == .moving else { return }
        let current: URL
        if let issued = entry.trash {
            current = issued
        } else {
            guard let root = entry.trashRoot, let located = referencedLocation(entry.reference),
                  systemPath(located.deletingLastPathComponent()) == systemPath(root) else { return }
            current = located
        }
        guard matches(current, entry.item), let fd = try? openDirectory(current.deletingLastPathComponent()) else { return }
        defer { close(fd) }
        guard let parent = try? identity(fd) else { return }
        entry.trash = current
        entry.trashParent = parent
        entry.phase = .trashed
    }

    func entries() throws -> [AgentCleanupEntry] { try history().rows }

    func history() throws -> (rows: [AgentCleanupEntry], unreadable: Int) {
        try withLock {
            let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            var rows: [AgentCleanupEntry] = []
            var unreadable = 0
            for file in files where file.pathExtension == "json" {
                guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                guard var entry = try? read(id) else { unreadable += 1; continue }
                let before = entry.phase
                if before != .restored && before != .unchanged { reconcile(&entry) }
                if entry.phase != before { try save(entry) }
                rows.append(entry)
            }
            return (rows.sorted { $0.date > $1.date }, unreadable)
        }
    }

    func move(reference: NSURL, original: URL, label: String, bytes: Int64,
              trashRoot: URL?, mover: (NSURL) throws -> URL?) throws -> String {
        try withLock {
            let source = original
            let fd = try openDirectory(source.deletingLastPathComponent())
            defer { close(fd) }
            guard let item = child(fd, source.lastPathComponent), item.type == S_IFDIR || item.type == S_IFREG,
                  let ref = reference.absoluteString, let actual = referencedLocation(ref), systemPath(actual) == systemPath(source) else {
                throw AgentCleanupIssue("清理前文件身份已变化")
            }
            var entry = AgentCleanupEntry(id: UUID(), date: Date(), label: label, bytes: bytes, original: source,
                item: item, originalParent: try identity(fd), reference: ref, trashRoot: trashRoot?.standardizedFileURL,
                phase: .moving, reviewRevision: reviewRevision)
            try save(entry)
            let destination: URL?
            do { destination = try mover(reference)?.standardizedFileURL }
            catch {
                if matches(source, item) { try fm.removeItem(at: path(for: entry.id)) }
                throw error
            }
            if let destination { entry.trash = destination }
            if let destination, systemPath(destination) != systemPath(source),
               matches(destination, item), let parent = try? openDirectory(destination.deletingLastPathComponent()) {
                defer { close(parent) }
                entry.trash = destination
                entry.trashParent = try identity(parent)
                entry.phase = .trashed
            } else { reconcile(&entry) }
            do { try save(entry) }
            catch { return "已移入废纸篓，重新打开清理记录以核对系统回执" }
            return entry.phase == .trashed ? "已移入废纸篓，可在清理记录中放回" : "已移入废纸篓，暂无法核对系统返回的位置"
        }
    }

    /// A managed container (e.g. Git's worktrees directory) may be recreated by its owner.
    /// A caller that independently verified its enclosing repository can pin the exact replacement.
    func restore(id: UUID, verifiedManagedParent: Int32? = nil) throws {
        try withLock {
            var entry = try read(id)
            reconcile(&entry)
            if entry.phase == .restored { try save(entry); return }
            guard entry.phase == .trashed || entry.phase == .restoring, let trash = entry.trash, let trashParent = entry.trashParent else {
                throw AgentCleanupIssue("尚未取得可验证的废纸篓位置")
            }
            let targetFD = try openDirectory(entry.original.deletingLastPathComponent())
            defer { close(targetFD) }
            let parentIdentity = try identity(targetFD)
            if parentIdentity != entry.originalParent {
                guard let verifiedManagedParent, try identity(verifiedManagedParent) == parentIdentity else {
                    throw AgentCleanupIssue("原目录身份已变化")
                }
            }
            let trashFD = try openDirectory(trash.deletingLastPathComponent())
            defer { close(trashFD) }
            guard try identity(trashFD) == trashParent else { throw AgentCleanupIssue("废纸篓目录已变化") }
            let target = entry.original.lastPathComponent
            guard child(targetFD, target) == nil else { throw AgentCleanupIssue("原位置已有同名项目，请先在 Finder 中处理") }

            let leaf = trash.lastPathComponent
            let stage = entry.stageName
            let alreadyStaged = entry.phase == .restoring && child(trashFD, stage) == entry.item
            if !alreadyStaged {
                guard child(trashFD, leaf) == entry.item else { throw AgentCleanupIssue("废纸篓项目已移走、清空或身份已变化") }
                entry.phase = .restoring
                try save(entry)
                // First claim the exact file under a private receipt-specific
                // name inside Trash. Verify after the rename as well as before
                // it so a replacement cannot be delivered to the original path.
                guard renameatx_np(trashFD, leaf, trashFD, stage, UInt32(RENAME_EXCL)) == 0 else {
                    throw AgentCleanupIssue("无法取得废纸篓项目，请检查位置和权限")
                }
            }
            guard child(trashFD, stage) == entry.item else {
                _ = renameatx_np(trashFD, stage, trashFD, leaf, UInt32(RENAME_EXCL))
                throw AgentCleanupIssue("废纸篓项目已被替换，已停止放回")
            }
            guard renameatx_np(trashFD, stage, targetFD, target, UInt32(RENAME_EXCL)) == 0 else {
                let collision = errno == EEXIST
                // If Finder has taken the old trash name, leave the staged
                // object in Trash. The persisted restoring phase can retry it.
                _ = renameatx_np(trashFD, stage, trashFD, leaf, UInt32(RENAME_EXCL))
                throw AgentCleanupIssue(collision ? "原位置已有同名项目，请先在 Finder 中处理" : "系统未允许放回，请检查目录权限")
            }
            entry.phase = .restored
            try save(entry)
        }
    }
}
