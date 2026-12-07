import CryptoKit
import Darwin
import Foundation

/// Opaque bytes belong to this macOS user. Desktop alone interprets or encrypts
/// saved credentials. The receipt records a fixed set of relative config paths.
struct ClaudeDesktopRestore {
    enum Phase: String, Codable { case captured, applying, active, restoring }
    struct FileImage: Codable, Equatable {
        let bytes: Data
        let mode: UInt16
        var digest: String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }
    }
    struct Receipt: Codable {
        let version: Int
        let created: Date
        var phase: Phase
        var originals: [String: FileImage]
        var after: [String: String]
        var activatedID: String?
        var mergedTargets: [String: FileImage]?
    }
    struct Review: Equatable { var hashes: [String: String]; var paths: [String] { hashes.keys.sorted() } }
    struct Profile: Identifiable { let id: String; let title: String }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    private static let normal = "Claude/claude_desktop_config.json"
    private static let third = "Claude-3p/claude_desktop_config.json"
    private static let library = "Claude-3p/configLibrary"
    private static let index = library + "/_meta.json"
    private static let journalDir = "Luma/ClaudeDesktopRestore"
    private static let journal = journalDir + "/restore.json"
    private static let missing = "absent"
    private static let fileLimit = 4 * 1_048_576
    private static let snapshotLimit = 24 * 1_048_576
    private let root: URL
    init(support: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]) {
        root = support.standardizedFileURL
    }
    private static func profileName(_ name: String) -> Bool {
        !name.hasPrefix(".") && name != "_meta.json" && name.hasSuffix(".json") &&
        name.count > 5 && name.utf8.count <= 240 && !name.contains("/") && name.rangeOfCharacter(from: .controlCharacters) == nil
    }
    private static func allowed(_ path: String) -> Bool {
        path == normal || path == third || path == index ||
        (path.hasPrefix(library + "/") && profileName(String(path.dropFirst(library.utf8.count + 1))))
    }

    private func withDirectory<T>(_ relative: String, create: Bool, _ body: (Int32) throws -> T) throws -> T? {
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw Failure("无法访问当前用户的应用支持目录。") }
        defer { close(fd) }
        for component in relative.split(separator: "/").map(String.init) {
            if create, mkdirat(fd, component, 0o700) < 0 && errno != EEXIST { throw Failure("无法创建配置目录。") }
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            if next < 0 && errno == ENOENT && !create { return nil }
            guard next >= 0 else { throw Failure("配置目录不可读或指向符号链接。") }
            var info = stat()
            guard fstat(next, &info) == 0, info.st_uid == getuid() else {
                close(next); throw Failure("该配置目录不属于当前用户。")
            }
            close(fd); fd = next
        }
        return try body(fd)
    }

    private func lock<T>(_ body: () throws -> T) throws -> T {
        guard let value = try withDirectory(Self.journalDir, create: true, { fd in
            guard fchmod(fd, 0o700) == 0 else { throw Failure("无法设置恢复点目录的私人权限。") }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("另一份栖光正在更新恢复点。") }
            defer { flock(fd, LOCK_UN) }
            return try body()
        }) else { throw Failure("无法锁定本机恢复点。") }
        return value
    }

    private func read(_ path: String, limit: Int = Self.fileLimit) throws -> FileImage? {
        let parts = path as NSString
        return try withDirectory(parts.deletingLastPathComponent, create: false) { parent -> FileImage? in
            let fd = openat(parent, parts.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            if fd < 0 && errno == ENOENT { return nil }
            guard fd >= 0 else { throw Failure("无法读取配置文件，或路径指向符号链接。") }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            var info = stat(), end = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
                  info.st_uid == getuid(), info.st_size >= 0, info.st_size <= limit else {
                throw Failure("配置文件的大小、类型或所有者超出支持范围。")
            }
            let bytes = try handle.read(upToCount: limit + 1) ?? Data()
            guard bytes.count == info.st_size, fstat(fd, &end) == 0,
                  end.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec,
                  end.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec else { throw Failure("配置在读取期间发生变化，请重试。") }
            return FileImage(bytes: bytes, mode: UInt16(info.st_mode & 0o777))
        } ?? nil
    }

    private func replace(_ path: String, image: FileImage?, expected: String, limit: Int = Self.fileLimit) throws {
        let parts = path as NSString
        _ = try withDirectory(parts.deletingLastPathComponent, create: image != nil) { fd in
            let changed = Failure("配置在核对后发生变化，已停止：" + path)
            let name = parts.lastPathComponent
            if let image {
                let temp = ".luma-" + UUID().uuidString
                let file = openat(fd, temp, O_CREAT | O_EXCL | O_WRONLY | O_CLOEXEC, 0o600)
                guard file >= 0 else { throw Failure("无法创建事务文件。") }
                let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
                defer { try? handle.close(); unlinkat(fd, temp, 0) }
                try handle.write(contentsOf: image.bytes)
                guard fchmod(file, mode_t(image.mode)) == 0 else { throw Failure("无法保存配置权限。") }
                try handle.synchronize()
                guard try (read(path, limit: limit)?.digest ?? Self.missing) == expected else { throw changed }
                if expected == Self.missing {
                    guard renameatx_np(fd, temp, fd, name, UInt32(RENAME_EXCL)) == 0 else { throw changed }
                } else {
                    guard renameat(fd, temp, fd, name) == 0 else { throw Failure("无法替换配置文件。") }
                }
            } else {
                guard try (read(path, limit: limit)?.digest ?? Self.missing) == expected else { throw changed }
                if expected != Self.missing, unlinkat(fd, name, 0) != 0 { throw Failure("无法还原文件原先不存在的状态。") }
            }
            guard fsync(fd) == 0 else { throw Failure("无法同步配置变更，请重新核对恢复点。") }
        }
    }

    private func files() throws -> [String: FileImage] {
        var paths = [Self.normal, Self.third, Self.index]
        _ = try withDirectory(Self.library, create: false) { fd in
            let copy = dup(fd)
            guard copy >= 0 else { throw Failure("无法读取配置清单。") }
            guard let dir = fdopendir(copy) else { close(copy); throw Failure("无法打开配置清单。") }
            defer { closedir(dir) }
            while true {
                errno = 0
                guard let entry = readdir(dir) else {
                    if errno != 0 { throw Failure("读取配置清单失败。") }
                    break
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                    String(decoding: bytes.prefix(while: { $0 != 0 }), as: UTF8.self)
                }
                if Self.profileName(name) { paths.append(Self.library + "/" + name) }
                guard paths.count <= 259 else { throw Failure("已超过 256 个本地配置，未创建恢复点。") }
            }
        }
        var images = [String: FileImage](), size = 0
        for path in paths {
            if let file = try read(path) {
                size += file.bytes.count
                guard size <= Self.snapshotLimit else { throw Failure("本机配置合计超过 24 MiB。") }
                images[path] = file
            }
        }
        return images
    }

    func receipt() throws -> Receipt? {
        guard let raw = try read(Self.journal, limit: 64 * 1_048_576) else { return nil }
        let r = try JSONDecoder().decode(Receipt.self, from: raw.bytes)
        guard r.version == 1, r.originals.keys.allSatisfy(Self.allowed), r.after.keys.allSatisfy(Self.allowed),
              (r.mergedTargets ?? [:]).keys.allSatisfy({ r.after[$0] != nil }),
              r.originals.values.allSatisfy({ $0.mode <= 0o777 && $0.bytes.count <= Self.fileLimit }),
              (r.mergedTargets ?? [:]).values.allSatisfy({ $0.mode <= 0o777 && $0.bytes.count <= Self.fileLimit }) else {
            throw Failure("恢复点格式无法识别。")
        }
        return r
    }
    private func save(_ receipt: Receipt?) throws {
        let image = try receipt.map { FileImage(bytes: try JSONEncoder().encode($0), mode: 0o600) }
        let maximum = 64 * 1_048_576
        try replace(Self.journal, image: image, expected: read(Self.journal, limit: maximum)?.digest ?? Self.missing, limit: maximum)
    }

    func capture() throws {
        try lock {
            guard try receipt() == nil else { throw Failure("已有恢复点。请先还原或放弃它。") }
            try save(Receipt(version: 1, created: Date(), phase: .captured, originals: try files(), after: [:]))
        }
    }
    private func changes(from r: Receipt) throws -> Review {
        guard r.phase == .captured else { throw Failure("请先创建导入前的恢复点。") }
        let current = try files()
        var hashes = [String: String]()
        for path in Set(current.keys).union(r.originals.keys) where current[path]?.bytes != r.originals[path]?.bytes {
            hashes[path] = current[path]?.digest ?? Self.missing
        }
        return Review(hashes: hashes)
    }
    func review() throws -> Review {
        guard let r = try receipt() else { throw Failure("没有恢复点。") }
        return try changes(from: r)
    }
    func register(_ approved: Review) throws {
        try lock {
            guard var r = try receipt(), !approved.hashes.isEmpty, approved == (try changes(from: r)) else {
                throw Failure("更改清单已更新，请重新查看。")
            }
            r.after = approved.hashes
            r.originals = r.originals.filter { approved.hashes[$0.key] != nil }
            r.phase = .active
            try save(r)
        }
    }

    private func object(_ image: FileImage?) throws -> [String: Any] {
        guard let image else { return [:] }
        guard let json = try JSONSerialization.jsonObject(with: image.bytes) as? [String: Any] else {
            throw Failure("原有 JSON 格式无法识别，未覆盖。")
        }
        return json
    }
    private func listed(_ metadata: [String: Any]) -> [Profile] {
        guard let entries = metadata["entries"] as? [[String: Any]] else { return [] }
        return entries.compactMap {
            guard let id = $0["id"] as? String, !id.isEmpty, id != "_meta", Self.profileName(id + ".json") else { return nil }
            return Profile(id: id, title: $0["name"] as? String ?? id)
        }
    }
    func profiles() throws -> [Profile] { listed(try object(read(Self.index))) }

    /// Switch among configurations Desktop has already validated and saved, with opaque secrets
    /// left in the vendor's own file. Write mode selection last, after its selected ID exists.
    func activate(id: String) throws {
        try lock {
            guard try receipt() == nil else { throw Failure("已有恢复点，请先还原或放弃。") }
            let order = [Self.index, Self.third, Self.normal]
            var old = [String: FileImage](), edits = [String: FileImage]()
            for path in order {
                let original = try read(path)
                if let original { old[path] = original }
                var json = try object(original)
                let key = path == Self.index ? "appliedId" : "deploymentMode"
                let value = path == Self.index ? id : "3p"
                if path == Self.index {
                    guard listed(json).contains(where: { $0.id == id }),
                          try read(Self.library + "/" + id + ".json") != nil else { throw Failure("所选 Desktop 配置已移除。") }
                }
                guard json[key] as? String != value else { continue }
                json[key] = value
                let bytes = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                edits[path] = FileImage(bytes: bytes, mode: original?.mode ?? 0o600)
            }
            guard !edits.isEmpty else { throw Failure("所选配置已经启用。") }
            var r = Receipt(version: 1, created: Date(), phase: .applying, originals: old.filter { edits[$0.key] != nil },
                            after: edits.mapValues(\.digest), activatedID: id)
            try save(r)
            do {
                for path in order {
                    if let image = edits[path] { try replace(path, image: image, expected: old[path]?.digest ?? Self.missing) }
                }
                r.phase = .active
                try save(r)
            } catch {
                // Partial writes are recoverable on the next launch; keep the receipt if interference blocks recovery.
                try restoreLocked(r)
                throw error
            }
        }
    }

    @discardableResult
    private func restoreLocked(_ original: Receipt) throws -> Int {
        var r = original
        guard r.phase != .captured else { throw Failure("请先核对并登记 Desktop 的更改。") }
        let paths = r.after.keys.sorted()
        func target(_ path: String) -> FileImage? { r.mergedTargets?[path] ?? r.originals[path] }
        for path in paths {
            let current = try read(path)
            let hash = current?.digest ?? Self.missing
            if hash == (target(path)?.digest ?? Self.missing) || hash == r.after[path] { continue }
            let conflict = Failure("登记后文件已被修改，已保留恢复点和当前文件：" + path)
            // Direct activation owns one field per file. Preserve unrelated changes made by
            // Desktop at next launch. Official imports can change opaque vendor fields, so
            // these require an exact match. Never guess when another tool selects a profile.
            guard r.phase == .active, let id = r.activatedID, let current,
                  [Self.normal, Self.third, Self.index].contains(path) else { throw conflict }
            let key = path == Self.index ? "appliedId" : "deploymentMode"
            var objectNow = try object(current)
            guard objectNow[key] as? String == (path == Self.index ? id : "3p") else { throw conflict }
            let before = try object(r.originals[path])
            objectNow[key] = before[key]
            if !NSDictionary(dictionary: objectNow).isEqual(to: before) {
                let bytes = try JSONSerialization.data(withJSONObject: objectNow, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
                if r.mergedTargets == nil { r.mergedTargets = [:] }
                r.mergedTargets?[path] = FileImage(bytes: bytes, mode: current.mode)
            }
            r.after[path] = hash
        }
        // Save the recovery plan before the first rename. A later run can recognize
        // both the original target and the content with preserved unrelated updates.
        r.phase = .restoring
        try save(r)
        for path in paths {
            let desired = target(path)
            let actual = try read(path)?.digest ?? Self.missing
            if actual == (desired?.digest ?? Self.missing) { continue }
            guard actual == r.after[path] else { throw Failure("配置在还原过程中发生变化：" + path) }
            try replace(path, image: desired, expected: actual)
        }
        for path in paths where try (read(path)?.digest ?? Self.missing) != (target(path)?.digest ?? Self.missing) {
            throw Failure("原配置未通过读回核验，已保留恢复点。")
        }
        try save(nil)
        return r.mergedTargets?.count ?? 0
    }
    @discardableResult
    func restore() throws -> Int {
        try lock {
            guard let r = try receipt() else { throw Failure("没有恢复点。") }
            return try restoreLocked(r)
        }
    }
    func discard() throws { try lock { try save(nil) } }
}
