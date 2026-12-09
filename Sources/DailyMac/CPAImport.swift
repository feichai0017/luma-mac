import CryptoKit
import Darwin
import Foundation

enum CPAImport {
    struct Failure: LocalizedError {
        let message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    struct Export {
        let provider: String
        let email: String
        let digest: String
        let payload: Data
        var preview: Export { Export(provider: provider, email: email, digest: digest, payload: Data()) }
        var key: String { provider + "|" + email }
        var destination: String { "luma-" + provider + "-" + CPAImport.hash(Data(key.utf8)) + ".json" }
    }

    struct Existing: Decodable {
        let name: String
        let provider: String?
        let email: String?
        let account: String?
    }

    enum Status: Equatable {
        case ready, duplicate, existing, conflict, invalid, imported, failed
        var label: String {
            switch self {
            case .ready: return "可导入"
            case .duplicate: return "相同副本，已跳过"
            case .existing: return "池中已有此身份"
            case .conflict: return "同一身份有不同导出，请重新选择"
            case .invalid: return "格式不支持"
            case .imported: return "已写入账号池"
            case .failed: return "导入失败"
            }
        }
    }

    struct Row: Identifiable {
        let id = UUID()
        let file: URL
        let record: Export?
        var status: Status
        var detail = ""
    }

    static func hash(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

    /// Reads exactly the selected regular file. No auth folder enumeration and no Keychain lookup.
    static func read(_ file: URL) throws -> Export {
        guard file.isFileURL, file.pathExtension.lowercased() == "json" else { throw Failure("请选择 CPA 导出的 JSON 文件。") }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("无法读取所选普通文件。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var stamp = stat()
        let limit = 256 * 1024
        guard fstat(fd, &stamp) == 0, stamp.st_mode & S_IFMT == S_IFREG, (1...limit).contains(Int(stamp.st_size)),
              let data = try handle.read(upToCount: limit + 1), data.count == Int(stamp.st_size),
              try handle.read(upToCount: 1)?.isEmpty != false else { throw Failure("所选文件不是受支持大小的 JSON。") }
        return try parse(data)
    }

    static func parse(_ data: Data) throws -> Export {
        guard data.count <= 256 * 1024, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let provider = object["type"] as? String, ["codex", "antigravity"].contains(provider),
              let source = object["email"] as? String, source.utf8.count <= 254,
              source.range(of: #"^[^\s@/]+@[^\s@/]+\.[^\s@/]+$"#, options: .regularExpression) == source.startIndex..<source.endIndex,
              !source.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              ["access_token", "refresh_token"].allSatisfy({ key in
                  guard let text = object[key] as? String else { return false }
                  return !text.isEmpty && text.utf8.count <= 64 * 1024 && text.utf8.allSatisfy { (33...126).contains($0) }
              }) else { throw Failure("需要含账号邮箱的 Codex 或 Antigravity CPA 导出。") }

        let common: Set<String> = ["type", "email", "access_token", "refresh_token", "expired", "disabled"]
        let extra: Set<String> = provider == "codex" ? ["account_id", "id_token", "last_refresh", "plan_type"] :
            ["expires_in", "timestamp", "project_id", "scope", "aicode_scope_granted", "paid_tier", "current_tier", "region", "antigravity_account_binding"]
        guard Set(object.keys).isSubset(of: common.union(extra)), object.values.allSatisfy({ $0 is String || $0 is NSNumber || $0 is NSNull }),
              object["disabled"] == nil || (object["disabled"] as? NSNumber).map({ CFGetTypeID($0) == CFBooleanGetTypeID() }) == true else {
            throw Failure("导出含本版无法核对的字段，请用 CPA 的官方登录或标准账号导出。")
        }
        let canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        return Export(provider: provider, email: source.lowercased(), digest: hash(canonical), payload: canonical)
    }

    static func present(_ record: Export, in records: [Existing]) -> Bool {
        records.contains { entry in
            if entry.name == record.destination { return true }
            guard entry.provider?.lowercased() == record.provider else { return false }
            return [entry.email, entry.account].compactMap { $0?.lowercased() }.contains(record.email)
        }
    }

    static func preview(files: [URL], existing: [Existing]) throws -> [Row] {
        guard (1...32).contains(files.count) else { throw Failure("每次可选择 1 至 32 个文件。") }
        var rows = files.map { file -> Row in
            do { return Row(file: file, record: try read(file).preview, status: .ready) }
            catch { return Row(file: file, record: nil, status: .invalid, detail: (error as? Failure)?.message ?? "无法读取所选文件。") }
        }
        let groups = Dictionary(grouping: rows.compactMap(\.record), by: \.key)
        var seen = Set<String>()
        for index in rows.indices {
            guard let item = rows[index].record else { continue }
            if Set((groups[item.key] ?? []).map(\.digest)).count > 1 { rows[index].status = .conflict }
            else if Self.present(item, in: existing) { rows[index].status = .existing }
            else if !seen.insert(item.key).inserted { rows[index].status = .duplicate }
        }
        return rows
    }

    /// Publish a complete 0600 file in the managed CPA auth-dir. linkat fails atomically
    /// if that identity's target already exists, including from another import process.
    static func install(_ row: Row, into directory: URL, existing: [Existing]) throws -> Status {
        guard [.ready, .failed].contains(row.status), let preview = row.record else { throw Failure("请重新核对所选文件。") }
        if present(preview, in: existing) { return .existing }
        let current = try read(row.file)
        guard current.digest == preview.digest else { throw Failure("文件已变化，请重新选择并核对。") }
        return try publish(current, into: directory)
    }

    static func installGrant(_ payload: Data, digest: String, into directory: URL, existing: [Existing]) throws -> Status {
        let current = try parse(payload)
        guard current.digest == digest else { throw Failure("授权已变化，请重新核对。") }
        if present(current, in: existing) { return .existing }
        return try publish(current, into: directory)
    }

    private static func publish(_ current: Export, into directory: URL) throws -> Status {
        let parent = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard parent >= 0 else { throw Failure("托管 CPA 的账号目录不可用。") }
        defer { close(parent) }
        var st = stat()
        guard fstat(parent, &st) == 0, st.st_uid == getuid(), (st.st_mode & 0o077) == 0 else {
            throw Failure("托管账号目录的访问权限不符。")
        }
        let temporary = ".luma-" + UUID().uuidString + ".tmp"
        let fd = openat(parent, temporary, O_CREAT | O_EXCL | O_NOFOLLOW | O_WRONLY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw Failure("无法创建托管导入文件。") }
        defer { close(fd); unlinkat(parent, temporary, 0) }
        try current.payload.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { throw Failure("导出为空。") }
            var offset = 0
            while offset < raw.count {
                let n = write(fd, base.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw Failure("托管目录写入失败。") }
                offset += n
            }
        }
        guard fsync(fd) == 0 else { throw Failure("无法保存导入文件。") }
        guard linkat(parent, temporary, parent, current.destination, 0) == 0 else {
            if errno == EEXIST { return .existing }
            throw Failure("文件未写入托管账号目录。")
        }
        return .imported
    }
}

extension CPAImport.Export {
    func checkProfile(_ profile: AccountProfile) throws {
        guard provider == profile.provider.rawValue else { throw CPAImport.Failure("服务商与档案不匹配。") }
        if profile.provider == .codex, let expected = profile.snapshot?.accountFingerprint,
           expected != QuotaProfile.codexIdentityFingerprint(email) {
            throw CPAImport.Failure("导出邮箱与最近核对的 Codex 身份不匹配。")
        }
    }
}
