import Darwin
import Foundation

struct MaintenanceRuleStore {
    struct Entry: Identifiable {
        let rule: MaintenanceRule
        let document: String
        let filename: String
        let enabled: Bool
        let generation: UUID
        var id: String { rule.id }
    }

    private struct Stored: Codable {
        let document: String
        let filename: String
        let enabled: Bool
        let generation: UUID
    }

    let directory: URL
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        directory = home.appendingPathComponent("Library/Application Support/Luma/MaintenanceRules", isDirectory: true)
    }

    private func openRoot(create: Bool) throws -> Int32? {
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw MaintenanceRuleError("无法访问规则目录。") }
        for part in directory.path.split(separator: "/").map(String.init) {
            var next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            if next < 0 && errno == ENOENT && create {
                if mkdirat(fd, part, 0o700) == 0 || errno == EEXIST {
                    next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                }
            }
            let failure = errno
            close(fd)
            if next < 0 {
                if failure == ENOENT && !create { return nil }
                throw MaintenanceRuleError("无法安全打开规则目录。")
            }
            fd = next
        }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_uid == geteuid(), st.st_mode & 0o022 == 0 else {
            close(fd); throw MaintenanceRuleError("规则目录的权限无法核对。")
        }
        return fd
    }

    func list() throws -> [Entry] {
        guard let fd = try openRoot(create: false) else { return [] }
        defer { close(fd) }
        return try read(fd)
    }

    private func read(_ root: Int32) throws -> [Entry] {
        let fd = openat(root, "rules.json", O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return [] }
        guard fd >= 0 else { throw MaintenanceRuleError("无法读取已保存的规则。") }
        defer { close(fd) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        var st = stat()
        let limit = 1_200_000
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(),
              st.st_nlink == 1, st.st_size <= limit, st.st_mode & 0o022 == 0,
              let data = try handle.read(upToCount: limit + 1), data.count <= limit,
              let stored = try? JSONDecoder().decode([Stored].self, from: data), stored.count <= 32 else {
            throw MaintenanceRuleError("规则记录无效，已暂停读取自定义规则。")
        }
        var entries: [Entry] = []
        for item in stored {
            let rule = try MaintenanceRule(document: item.document)
            try validate(rule, against: entries)
            entries.append(.init(rule: rule, document: item.document, filename: item.filename, enabled: item.enabled, generation: item.generation))
        }
        return entries
    }

    private func lock<T>(exclusive: Bool, _ action: (Int32) throws -> T) throws -> T {
        guard let root = try openRoot(create: exclusive) else { throw MaintenanceRuleError("规则已移除，请重新检查。") }
        defer { close(root) }
        let file = openat(root, "rules.lock", (exclusive ? O_CREAT | O_RDWR : O_RDONLY) | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard file >= 0 else { throw MaintenanceRuleError("无法打开规则锁。") }
        defer { close(file) }
        var st = stat()
        guard fstat(file, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_uid == geteuid(), st.st_nlink == 1,
              flock(file, exclusive ? LOCK_EX : LOCK_SH) == 0 else { throw MaintenanceRuleError("无法锁定规则记录。") }
        return try action(root)
    }

    private func save(_ entries: [Entry], root: Int32) throws {
        let payload = entries.map { Stored(document: $0.document, filename: $0.filename, enabled: $0.enabled, generation: $0.generation) }
        let data = try JSONEncoder().encode(payload)
        let tmp = UUID().uuidString
        let fd = openat(root, tmp, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw MaintenanceRuleError("无法写入规则。") }
        defer { close(fd); _ = unlinkat(root, tmp, 0) }
        let stream = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        try stream.write(contentsOf: data)
        try stream.synchronize()
        guard renameat(root, tmp, root, "rules.json") == 0 else { throw MaintenanceRuleError("保存规则失败。") }
    }

    private func validate(_ rule: MaintenanceRule, against others: [Entry]) throws {
        let path = rule.path.lowercased()
        for row in others {
            let existing = row.rule.path.lowercased()
            guard row.id != rule.id, existing != path, !existing.hasPrefix(path + "/"), !path.hasPrefix(existing + "/") else {
                throw MaintenanceRuleError("该规则与已有规则的 ID 或目录重叠。")
            }
        }
    }

    func preview(document: String, filename: String) throws -> (entry: Entry, replacing: UUID?) {
        let rule = try MaintenanceRule(document: document)
        let entries = try list()
        let previous = entries.first { $0.id == rule.id }
        let remaining = entries.filter { $0.id != rule.id }
        try validate(rule, against: remaining)
        guard remaining.count < 32 else { throw MaintenanceRuleError("最多保存 32 条规则。") }
        guard !filename.isEmpty, filename.utf8.count <= 255, !filename.contains("/"),
              !filename.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { throw MaintenanceRuleError("规则文件名无效。") }
        return (.init(rule: rule, document: document, filename: filename, enabled: previous?.enabled ?? true, generation: UUID()), previous?.generation)
    }

    func install(_ draft: Entry, replacing expected: UUID?) throws {
        try lock(exclusive: true) { root in
            var entries = try read(root)
            guard entries.first(where: { $0.id == draft.id })?.generation == expected else { throw MaintenanceRuleError("已安装规则有变化，请重新预览。") }
            entries.removeAll { $0.id == draft.id }
            try validate(draft.rule, against: entries)
            guard entries.count < 32 else { throw MaintenanceRuleError("最多保存 32 条规则。") }
            entries.append(draft)
            try save(entries, root: root)
        }
    }

    /// nil removes an entry. Every change invalidates previously issued cleanup previews.
    func change(_ entry: Entry, enabled: Bool?) throws {
        try lock(exclusive: true) { root in
            var entries = try read(root)
            guard let index = entries.firstIndex(where: { $0.id == entry.id && $0.generation == entry.generation }) else {
                throw MaintenanceRuleError("规则已有变化，请重新打开设置。")
            }
            let old = entries.remove(at: index)
            if let enabled {
                entries.insert(.init(rule: old.rule, document: old.document, filename: old.filename, enabled: enabled, generation: UUID()), at: index)
            }
            try save(entries, root: root)
        }
    }

    func withActive<T>(_ entry: Entry, _ action: () throws -> T) throws -> T {
        try lock(exclusive: false) { root in
            guard try read(root).contains(where: { $0.id == entry.id && $0.enabled && $0.generation == entry.generation }) else {
                throw MaintenanceRuleError("规则已变更，请重新检查。")
            }
            return try action()
        }
    }
}
