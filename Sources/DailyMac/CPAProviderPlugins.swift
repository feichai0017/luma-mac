import Foundation

struct CPAProviderPlugins {
    struct Installed: Decodable, Identifiable {
        struct Metadata: Decodable { let name, version: String? }
        let id: String
        let metadata: Metadata?
        let enabled, configured, registered, effective_enabled: Bool
        private let path: String
        var managed = false
        var present: Bool { registered || !path.isEmpty }
        var title: String { metadata?.name ?? id }
        var status: String {
            if effective_enabled { return "已生效" }
            if !present { return "文件缺失" }
            if !enabled { return "已停用" }
            return registered ? "尚未生效" : "尚未加载"
        }
        enum CodingKeys: String, CodingKey {
            case id, metadata, configured, enabled, registered, effective_enabled, path
        }
    }
    struct Entry: Decodable, Identifiable {
        struct Platform: Decodable { let goos, goarch: String }
        let id, name, source_id, source_url, store_id: String
        let author, version: String?
        let installed, configured: Bool
        let auth_required, auth_configured: Bool?
        let tags: [String]?
        let platforms: [Platform]?

        var officialProvider: Bool {
            source_id == "official" && source_url == CPAProviderPluginConfig.registry && store_id == "official/" + id
                && CPAProviderPluginConfig.validID(id) && tags?.contains { $0.lowercased() == "provider" } == true
        }
        var installable: Bool {
            #if arch(arm64)
            let arch = "arm64"
            #else
            let arch = "amd64"
            #endif
            let supported = platforms?.isEmpty != false || platforms?.contains { $0.goos == "darwin" && $0.goarch == arch } == true
            return !installed && !configured && supported && !(auth_required == true && auth_configured != true)
        }
    }
    struct Snapshot {
        let installed: [Installed]
        let entries: [Entry]
        var storeIssue: String?
    }
    struct InstalledList: Decodable { let plugins: [Installed] }
    struct Catalog: Decodable {
        struct Origin: Decodable { let id, url: String }
        struct OriginError: Decodable { let source_id: String }
        let sources: [Origin]
        let source_errors: [OriginError]?
        let plugins: [Entry]
    }
    enum Action {
        case install(Entry), remove(Installed), setEnabled(Installed, Bool)
        var title: String {
            switch self {
            case .install: return "安装"
            case .remove: return "移除"
            case .setEnabled(_, let enabled): return enabled ? "启用" : "停用"
            }
        }
        var name: String {
            switch self {
            case .install(let item): return item.name
            case .remove(let item), .setEnabled(let item, _): return item.title
            }
        }
    }
    let root: URL
    let send: (String, String, Data?) async throws -> Data

    func snapshot() async throws -> Snapshot {
        let installed = try await installedList()
        do { return Snapshot(installed: installed, entries: try await catalog()) }
        catch is CancellationError { throw CancellationError() }
        catch { return Snapshot(installed: installed, entries: [], storeIssue: error.localizedDescription) }
    }

    func installedList() async throws -> [Installed] {
        let data = try await send("GET", "/plugins", nil)
        guard let rows = try? JSONDecoder().decode(InstalledList.self, from: data).plugins, rows.count <= 1024,
              rows.allSatisfy({ CPAProviderPluginConfig.validID($0.id) }), Set(rows.map(\.id)).count == rows.count else {
            throw CPAPluginIssue("CPA 返回的本机插件清单无效。")
        }
        let managed = try CPAProviderPluginConfig.managedIDs(in: root)
        return rows.map { row in
            var item = row
            item.managed = row.configured && managed.contains(row.id)
            return item
        }.sorted { $0.id < $1.id }
    }

    func catalog() async throws -> [Entry] {
        let data = try await send("GET", "/plugins/store", nil)
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data), catalog.plugins.count <= 2048,
              catalog.sources.contains(where: { $0.id == "official" && $0.url == CPAProviderPluginConfig.registry }),
              catalog.source_errors?.contains(where: { $0.source_id == "official" }) != true else {
            throw CPAPluginIssue("CPA 暂时无法核对官方商店。")
        }
        let rows = catalog.plugins.filter(\.officialProvider)
        guard Set(rows.map(\.id)).count == rows.count else { throw CPAPluginIssue("商店返回了重复插件。") }
        return rows.sorted { $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name }
    }

    private func manifest(_ id: String) async throws -> [String: Any] {
        let data = try await send("GET", "/config/plugins/configs/" + id + "/store", nil)
        guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              CPAProviderPluginConfig.validManifest(value, id: id) else { throw CPAPluginIssue("CPA 无法核实该插件的官方商店来源。") }
        return value
    }

    private func confirm(_ id: String, _ matches: (Installed?) -> Bool) async throws -> Bool {
        // v8 acknowledges a configuration change before the runtime finishes reloading it.
        for attempt in 0..<12 {
            if matches(try await installedList().first { $0.id == id }) { return true }
            if attempt < 11 { try await Task.sleep(for: .milliseconds(250)) }
        }
        return false
    }

    private func verifiedManifest(_ item: Installed) async throws -> [String: Any] {
        guard CPAProviderPluginConfig.validID(item.id),
              let row = try await installedList().first(where: { $0.id == item.id }),
              row.managed, item.enabled == row.enabled else { throw CPAPluginIssue("插件状态已变化，请刷新后重新选择。") }
        let saved = try await manifest(item.id)
        guard try CPAProviderPluginConfig.matches(saved, id: item.id, root: root) else {
            throw CPAPluginIssue("本机记录与 CPA 的插件来源或版本不一致。")
        }
        return saved
    }

    func change(_ action: Action) async throws {
        try await CPAPluginChanges.shared.perform {
            switch action {
            case .install(let selected): try await install(selected)
            case .remove(let item): try await remove(item)
            case .setEnabled(let item, let enabled): try await setEnabled(enabled, for: item)
            }
        }
    }

    private func install(_ selected: Entry) async throws {
        guard selected.officialProvider, let current = try await catalog().first(where: { $0.id == selected.id }),
              current.version == selected.version else { throw CPAPluginIssue("商店条目已变化，请刷新后重新选择。") }
        guard current.installable, try await !installedList().contains(where: { $0.id == current.id }) else {
            throw CPAPluginIssue("此插件已存在或当前 Mac 不满足安装条件。")
        }
        let body = try current.version.flatMap { $0.isEmpty ? nil : try JSONEncoder().encode(["version": $0]) }
        let data = try await send("POST", "/plugins/store/" + current.id + "/install?source=official", body)
        struct Receipt: Decodable { let id, status, source_id, source_url: String }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.id == current.id, receipt.status == "installed",
              receipt.source_id == "official", receipt.source_url == CPAProviderPluginConfig.registry else {
            throw CPAPluginIssue("CPA 未确认官方插件安装。")
        }
        let saved = try await manifest(current.id)
        guard try await confirm(current.id, { $0?.present == true && $0?.configured == true }) else {
            throw CPAPluginIssue("插件配置已写入，安装清单尚未确认。请刷新查看。")
        }
        try CPAProviderPluginConfig.save(saved, id: current.id, root: root)
    }

    private func remove(_ item: Installed) async throws {
        _ = try await verifiedManifest(item)
        let data = try await send("DELETE", "/plugins/" + item.id, nil)
        struct Receipt: Decodable { let id, status: String }
        guard let receipt = try? JSONDecoder().decode(Receipt.self, from: data), receipt.id == item.id, receipt.status == "deleted",
              try await confirm(item.id, { $0 == nil }) else {
            throw CPAPluginIssue("CPA 尚未确认插件已经移除。请刷新查看。")
        }
        try CPAProviderPluginConfig.save(nil, id: item.id, root: root)
    }

    private func setEnabled(_ enabled: Bool, for item: Installed) async throws {
        let saved = try await verifiedManifest(item)
        let path = "/config/plugins/configs/" + item.id + "/enabled"
        guard item.present, enabled != item.enabled else { throw CPAPluginIssue("插件状态已变化，请刷新后重试。") }
        // Record the requested state before a restart can discard the run-specific YAML.
        try CPAProviderPluginConfig.save(saved, id: item.id, root: root, enabled: enabled)
        do {
            let data = try await send("PUT", path, try JSONEncoder().encode(enabled))
            struct Receipt: Decodable { let status: String }
            guard try JSONDecoder().decode(Receipt.self, from: data).status == "ok" else {
                throw CPAPluginIssue("CPA 未确认插件设置。")
            }
        } catch {
            // A dropped reply can still mean the server applied the update.
            let current = try? await send("GET", path, nil)
            if current.flatMap({ try? JSONDecoder().decode(Bool.self, from: $0) }) != enabled {
                try CPAProviderPluginConfig.save(saved, id: item.id, root: root, enabled: item.enabled)
                throw error
            }
        }
        guard try await confirm(item.id, { $0?.enabled == enabled && $0?.effective_enabled == enabled }) else {
            throw CPAPluginIssue("已保存开关设置，CPA 尚未确认实际生效状态。请刷新或重启托管服务。")
        }
    }

    static func local(port: UInt16, key: String, root: URL, ownsListener: @escaping () -> Bool) -> Self {
        Self(root: root) { method, path, body in
            guard await Task.detached(priority: .utility, operation: ownsListener).value else { throw CPAPluginIssue("请先在栖光中启动托管 CPA。") }
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.connectionProxyDictionary = ["HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0, "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0]
            config.timeoutIntervalForRequest = 45
            config.timeoutIntervalForResource = 90
            let session = URLSession(configuration: config, delegate: CPANoRedirect(), delegateQueue: nil)
            defer { session.invalidateAndCancel() }
            let url = URL(string: "http://127.0.0.1:\(port)/v8/management" + path)!
            var request = URLRequest(url: url)
            request.httpMethod = method
            request.httpBody = body
            if body != nil { request.setValue("application/json", forHTTPHeaderField: "Content-Type") }
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == url else { throw CPAPluginIssue("托管服务响应无效。") }
            switch http.statusCode {
            case 200: break
            case 401, 403: throw CPAPluginIssue("托管 CPA 拒绝了管理请求，请核对服务状态。")
            case 404: throw CPAPluginIssue("此 CPA 版本缺少插件或对应的 v8 接口。")
            case 409: throw CPAPluginIssue("插件正在使用或安装来源冲突。请刷新，必要时重启托管服务。")
            case 429:
                if let value = http.value(forHTTPHeaderField: "Retry-After"), let seconds = Int(value), (1...604_800).contains(seconds) {
                    throw CPAPluginIssue("官方商店请求受限，请在 \((seconds + 59) / 60) 分钟后重试。")
                }
                throw CPAPluginIssue("官方商店请求受限，请稍后重试。")
            case 502: throw CPAPluginIssue("CPA 无法从官方商店获取目录或安装包。")
            default: throw CPAPluginIssue("CPA 插件操作返回 HTTP \(http.statusCode)，请刷新查看现状。")
            }
            let limit = 4 << 20
            guard http.expectedContentLength <= limit else { throw CPAPluginIssue("插件响应超过大小限制。") }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw CPAPluginIssue("插件响应超过大小限制。") }
                data.append(byte)
            }
            return data
        }
    }
}

private actor CPAPluginChanges {
    static let shared = CPAPluginChanges()
    private var active = false

    func perform(_ change: () async throws -> Void) async throws {
        guard !active else { throw CPAPluginIssue("正在处理另一个插件，请稍后重试。") }
        active = true
        defer { active = false }
        try await change()
    }
}
