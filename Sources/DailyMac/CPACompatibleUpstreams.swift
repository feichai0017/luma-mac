import Darwin
import Foundation
import Security

struct CPACompatibleUpstream: Codable, Equatable, Identifiable {
    var id = UUID()
    var name: String
    var base: String
    var models: [String]
    fileprivate var credential: UUID?
    init(name: String, base: String, models: [String]) {
        self.name = name
        self.base = base
        self.models = models
    }

    func validate() throws {
        guard name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9_-]{0,47}\z"#, options: .regularExpression) != nil else {
            throw GatewayPoolError("上游名称需为 1 至 48 个英文字母、数字、短横或下划线。")
        }
        try GatewayCustomEndpoint(base: base, tracks: [.chat]).validate()
        guard !models.isEmpty, models.count <= 64, Set(models).count == models.count,
              models.allSatisfy({ model in
                  CPALocalAPI.validModel(model) && model.split(separator: "/", omittingEmptySubsequences: false)
                    .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
              }) else { throw GatewayPoolError("请明确填写 1 至 64 个有效且互不重复的模型 ID。") }
    }
}

protocol CPACompatibleSecrets {
    func insert(_ value: String, id: UUID) throws
    func read(_ id: UUID) throws -> String
    func remove(_ id: UUID) throws
}

struct CPACompatibleKeychain: CPACompatibleSecrets {
    private func item(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "org.luma-mac.cpa.compatible.v1",
         kSecAttrAccount as String: id.uuidString, kSecAttrSynchronizable as String: false]
    }
    func insert(_ value: String, id: UUID) throws {
        var query = item(id)
        query[kSecValueData as String] = Data(value.utf8)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw GatewayPoolError("无法在本机钥匙串保存上游密钥。") }
    }
    func read(_ id: UUID) throws -> String {
        var query = item(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw GatewayPoolError("无法读取栖光保存的上游密钥，请解锁钥匙串或重新填写。")
        }
        return key
    }
    func remove(_ id: UUID) throws {
        let status = SecItemDelete(item(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw GatewayPoolError("未能移除旧密钥。") }
    }
}

struct CPACompatibleStore {
    struct Snapshot: Codable {
        var version = 1
        var revision: UUID?
        var upstreams: [CPACompatibleUpstream] = []
    }
    let root: URL
    var secrets: any CPACompatibleSecrets = CPACompatibleKeychain()
    private var index: URL { root.appendingPathComponent("compatible-upstreams.json") }
    private var pending: URL { root.appendingPathComponent(".compatible-key-change.json") }

    func snapshot() throws -> Snapshot {
        guard FileManager.default.fileExists(atPath: index.path) else { return .init() }
        let info = try index.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, let size = info.fileSize, size < 1 << 20 else {
            throw GatewayPoolError("栖光上游清单的文件格式异常。")
        }
        let value = try JSONDecoder().decode(Snapshot.self, from: Data(contentsOf: index))
        guard value.version == 1, value.revision != nil else { throw GatewayPoolError("当前版本无法读取上游清单。") }
        try Self.validate(value.upstreams)
        return value
    }

    /// The child inherits this locked, empty descriptor as stdin. The kernel
    /// releases the lease even if the app quits while the CPA child is running.
    func lease() throws -> FileHandle {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attributes = try fm.attributesOfItem(atPath: root.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid() else {
            throw GatewayPoolError("托管目录的所有者或类型异常。")
        }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
        let fd = open(root.appendingPathComponent(".luma-service.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw GatewayPoolError("无法锁定栖光托管目录。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw GatewayPoolError("请先停止托管 CPA，或等待正在执行的编辑完成。") }
        return handle
    }

    func save(_ draft: CPACompatibleUpstream, newKey: String, expected: UUID?) throws {
        let lock = try lease()
        defer { try? lock.close() }
        try recoverKeyChange()
        var value = try current(expected: expected)
        var entry = draft
        let previous = value.upstreams.first { $0.id == entry.id }
        entry.credential = previous?.credential
        try entry.validate()
        guard newKey.isEmpty || Self.validKey(newKey) else { throw GatewayPoolError("请输入有效的单行 API Key。") }
        if newKey.isEmpty, previous?.base != entry.base || entry.credential == nil {
            throw GatewayPoolError("新增上游或更换地址时，请填写该地址的 API Key。")
        }
        let replacement = newKey.isEmpty ? nil : UUID()
        if let replacement { entry.credential = replacement }
        if let position = value.upstreams.firstIndex(where: { $0.id == entry.id }) { value.upstreams[position] = entry }
        else { value.upstreams.append(entry) }
        try Self.validate(value.upstreams)
        if let replacement { try recordChange([replacement, previous?.credential].compactMap { $0 }) }
        do {
            if let replacement { try secrets.insert(newKey, id: replacement) }
            try persist(value)
        } catch {
            try recoverKeyChange()
            throw error
        }
        try recoverKeyChange()
    }

    func remove(_ id: UUID, expected: UUID?) throws {
        let lock = try lease()
        defer { try? lock.close() }
        try recoverKeyChange()
        var value = try current(expected: expected)
        guard let index = value.upstreams.firstIndex(where: { $0.id == id }) else { throw GatewayPoolError("该上游已移除。") }
        let removed = value.upstreams.remove(at: index)
        if let key = removed.credential { try recordChange([key]) }
        try persist(value)
        try recoverKeyChange()
    }

    // The atomic index is authoritative after a crash between Keychain and
    // filesystem writes. The journal contains slot IDs, never their values.
    private func recordChange(_ slots: [UUID]) throws {
        try replace(try JSONEncoder().encode(slots), at: pending)
    }
    func recoverKeyChange() throws {
        guard FileManager.default.fileExists(atPath: pending.path) else { return }
        let info = try pending.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 128 else {
            throw GatewayPoolError("上次密钥变更的恢复记录异常。")
        }
        let slots = try JSONDecoder().decode([UUID].self, from: Data(contentsOf: pending))
        guard (1...2).contains(slots.count) else { throw GatewayPoolError("上次密钥变更的恢复记录异常。") }
        let active = Set(try snapshot().upstreams.compactMap(\.credential))
        for id in slots where !active.contains(id) { try secrets.remove(id) }
        try FileManager.default.removeItem(at: pending)
    }

    private func current(expected: UUID?) throws -> Snapshot {
        let value = try snapshot()
        guard value.revision == expected else { throw GatewayPoolError("上游清单已更改，请重新载入后编辑。") }
        return value
    }
    private static func validKey(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 4096 && key.utf8.allSatisfy { (33...126).contains($0) }
    }
    private static func validate(_ entries: [CPACompatibleUpstream]) throws {
        let models = entries.flatMap(\.models)
        guard entries.count <= 32, Set(entries.map(\.id)).count == entries.count,
              Set(entries.map { $0.name.lowercased() }).count == entries.count,
              Set(entries.compactMap(\.credential)).count == entries.count,
              Set(models).count == models.count else {
            throw GatewayPoolError("最多可添加 32 个上游。名称和对外提供的模型 ID 必须唯一。")
        }
        for entry in entries { try entry.validate() }
    }
    private func persist(_ snapshot: Snapshot) throws {
        var next = snapshot
        next.revision = UUID()
        try replace(try JSONEncoder().encode(next), at: index)
    }
    private func replace(_ data: Data, at target: URL) throws {
        let temporary = root.appendingPathComponent(".upstreams-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temporary) }
        try Self.writePrivate(data, to: temporary)
        guard rename(temporary.path, target.path) == 0 else { throw GatewayPoolError("无法原子保存上游清单。") }
    }
    static func writePrivate(_ data: Data, to url: URL) throws {
        let fd = open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw GatewayPoolError("无法创建栖光专用配置。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.synchronize()
        try handle.close()
    }
    func section() throws -> String {
        let entries = try snapshot().upstreams
        guard !entries.isEmpty else { return "" }
        let rows: [[String: Any]] = try entries.map { entry in
            guard let id = entry.credential else { throw GatewayPoolError("缺少上游密钥位置。") }
            let key = try secrets.read(id)
            guard Self.validKey(key) else { throw GatewayPoolError("保存的上游密钥无效。") }
            return ["name": entry.name, "base-url": entry.base, "keys": [["api-key": key]],
                    "models": entry.models.map { ["name": $0, "alias": $0] }]
        }
        // A JSON flow collection is also valid YAML and quotes every user field.
        let json = try JSONSerialization.data(withJSONObject: rows, options: [.sortedKeys, .withoutEscapingSlashes])
        return "\napi-keys:\n  openai-compatibility: " + String(decoding: json, as: UTF8.self) + "\n"
    }
}
