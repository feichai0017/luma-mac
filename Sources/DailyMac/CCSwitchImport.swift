import CryptoKit
import Foundation
import SQLite3

/// Read the user-selected v4 SQLite provider catalog. Scripts, hooks and dynamic credentials are never evaluated.
enum CCSwitchImport {
    struct Candidate: Identifiable {
        let id: UUID
        let client: String
        let name: String
        let endpoint: GatewayCustomEndpoint
        let model: String?
        let library: [String]
        fileprivate let credential: String?
        var hasCredential: Bool { credential != nil }
        var accountName: String { "CC · " + name + " · " + String(id.uuidString.prefix(8)) }
        func secret(manual: String) throws -> String {
            if !manual.isEmpty, LocalGatewayHeader.acceptsKey(manual) { return manual }
            if manual.isEmpty, let credential { return credential }
            throw GatewayPoolError("请选择有效的静态密钥或输入此服务的 API 密钥。")
        }
    }
    struct Preview { var candidates = [Candidate](); var skipped = 0; var limited = false }

    static func read(_ selected: URL) throws -> Preview {
        guard let stamp = CareStamp.read(selected), stamp.isRegular, stamp.isOnline,
              let canonical = CareFiles.canonical(selected), CareStamp.read(canonical) == stamp else {
            throw GatewayPoolError("请选择本地已下载的 cc-switch SQLite 数据库文件。")
        }
        try CareLocality().requireLocal(canonical)
        let fm = FileManager.default
        if fm.fileExists(atPath: canonical.path + "-wal") && !fm.fileExists(atPath: canonical.path + "-shm") {
            throw GatewayPoolError("数据库使用中，请关闭 cc-switch 后重新选择完整的数据库。")
        }
        let db = try OpenCodeDatabase(canonical)
        let physical = try db.statement("SELECT type, sql FROM sqlite_schema WHERE name = 'providers'") { st in
            guard sqlite3_step(st) == SQLITE_ROW else { return false }
            return string(st, 0) == "table" && (string(st, 1)?.uppercased().hasPrefix("CREATE TABLE ") == true)
        }
        guard physical else { throw GatewayPoolError("文件缺少 cc-switch 的 providers 数据表。") }
        return try db.statement("""
            SELECT id, app_type, name,
              CASE WHEN length(CAST(settings_config AS blob)) <= 262144 THEN settings_config END,
              CASE WHEN length(CAST(meta AS blob)) <= 131072 THEN meta END
            FROM providers ORDER BY id, app_type LIMIT 257
            """) { stmt in
                var report = Preview(), seen = Set<UUID>()
                while true {
                    try Task.checkCancellation()
                    let status = sqlite3_step(stmt)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw GatewayPoolError("数据库读取未完成，请关闭 cc-switch 后重试。") }
                    if report.candidates.count + report.skipped == 256 { report.limited = true; break }
                    guard let id = string(stmt, 0), let app = string(stmt, 1), let label = string(stmt, 2),
                          let settings = string(stmt, 3), let meta = string(stmt, 4),
                          let row = parse(id: id, app: app, label: label, settings: settings, metadata: meta),
                          seen.insert(row.id).inserted else { report.skipped += 1; continue }
                    report.candidates.append(row)
                }
                return report
        }
    }

    private static func string(_ stmt: OpaquePointer, _ col: Int32) -> String? {
        guard sqlite3_column_type(stmt, col) == SQLITE_TEXT, let ptr = sqlite3_column_text(stmt, col) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, col))
        guard count <= 262144 else { return nil }
        return String(bytes: UnsafeBufferPointer(start: ptr, count: count), encoding: .utf8)
    }

    private static func object(_ wire: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(wire.utf8))) as? [String: Any]
    }
    private static func stableID(_ app: String, _ id: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(("cc-switch-v4\u{0}" + app + "\u{0}" + id).utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0f) | 0x80
        bytes[8] = (bytes[8] & 0x3f) | 0x80
        return bytes.withUnsafeBytes { NSUUID(uuidBytes: $0.bindMemory(to: UInt8.self).baseAddress!) as UUID }
    }

    // Only understand literal TOML sections/keys used in cc-switch-generated Codex presets.
    // Ambiguous active tables and alternate authentication methods stay out of the import.
    private static func codex(_ toml: String) -> (base: String, model: String?, token: String?)? {
        var section = "", provider: String?, model: String?, values = [String: [String: String]]()
        var blocked = Set<String>(), sections = Set<String>()
        for line in toml.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if trimmed.contains("\"\"\"") || trimmed.contains("'''") { return nil }
            if trimmed.hasPrefix("[") {
                guard let end = trimmed.firstIndex(of: "]") else { return nil }
                section = String(trimmed[trimmed.index(after: trimmed.startIndex)..<end])
                let trailing = trimmed[trimmed.index(after: end)...].trimmingCharacters(in: .whitespaces)
                guard trailing.isEmpty || trailing.hasPrefix("#"), sections.insert(section).inserted else { return nil }
                continue
            }
            guard let split = trimmed.firstIndex(of: "=") else { return nil }
            let key = trimmed[..<split].trimmingCharacters(in: .whitespaces)
            if key.contains(".") { return nil }
            let raw = trimmed[trimmed.index(after: split)...].trimmingCharacters(in: .whitespaces)
            let supported = ["model_provider", "model", "base_url", "wire_api", "experimental_bearer_token"]
            if !supported.contains(key) {
                if ["env_key","http_headers","env_http_headers","auth","aws","gateway_oauth","query_params"].contains(key) { blocked.insert(section) }
                continue
            }
            guard values[section]?[key] == nil, let quote = raw.first, quote == "\"" || quote == "'",
                  let end = raw.dropFirst().firstIndex(of: quote) else { return nil }
            let tail = raw[raw.index(after: end)...].trimmingCharacters(in: .whitespaces)
            guard tail.isEmpty || tail.hasPrefix("#") else { return nil }
            let literal = String(raw[raw.index(after: raw.startIndex)..<end])
            guard !literal.contains("\\") else { return nil }
            values[section, default: [:]][key] = literal
            if section.isEmpty && key == "model_provider" { provider = literal }
            if section.isEmpty && key == "model" { model = literal }
        }
        guard let provider, provider.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else { return nil }
        let active = "model_providers." + provider
        guard !blocked.contains(active), !sections.contains(where: { $0.hasPrefix(active + ".") }),
              let table = values[active], table["wire_api"] == nil || table["wire_api"] == "responses",
              let base = table["base_url"] else { return nil }
        return (base, model, table["experimental_bearer_token"])
    }

    static func parse(id: String, app: String, label: String, settings: String, metadata: String) -> Candidate? {
        guard !id.isEmpty, id.utf8.count <= 256, let config = object(settings), let meta = object(metadata),
              meta["isFullUrl"] as? Bool != true else { return nil }
        let format = meta["apiFormat"] as? String
        let rawBase: String, track: GatewayTrack
        var model: String?, library = [String](), token: String?, bearer = false
        var appendV1 = false
        switch app {
        case "claude":
            guard let env = config["env"] as? [String: Any], let base = env["ANTHROPIC_BASE_URL"] as? String,
                  config["apiKeyHelper"] == nil, env["ANTHROPIC_CUSTOM_HEADERS"] == nil,
                  !["CLAUDE_CODE_USE_BEDROCK","CLAUDE_CODE_USE_VERTEX","CLAUDE_CODE_USE_FOUNDRY"].contains(where: { env[$0] != nil }) else { return nil }
            rawBase = base; appendV1 = true
            switch format ?? "anthropic" {
            case "anthropic": track = .messages
            case "openai_chat": track = .chat
            case "openai_responses": track = .responses
            default: return nil
            }
            let auth = env["ANTHROPIC_AUTH_TOKEN"] as? String
            bearer = track == .messages && auth?.isEmpty == false
            token = auth?.isEmpty == false ? auth : env["ANTHROPIC_API_KEY"] as? String
            model = config["model"] as? String ?? env["ANTHROPIC_MODEL"] as? String
            library = ["ANTHROPIC_MODEL","ANTHROPIC_DEFAULT_OPUS_MODEL","ANTHROPIC_DEFAULT_SONNET_MODEL","ANTHROPIC_DEFAULT_HAIKU_MODEL"]
                .compactMap { env[$0] as? String }
        case "codex":
            guard let raw = config["config"] as? String, let target = codex(raw),
                  format == nil || format == "openai_responses" else { return nil }
            rawBase = target.base; track = .responses; model = target.model
            token = target.token ?? (config["auth"] as? [String: Any])?["OPENAI_API_KEY"] as? String
        case "opencode":
            guard let npm = config["npm"] as? String, let options = config["options"] as? [String: Any],
                  let base = options["baseURL"] as? String, options["headers"] == nil else { return nil }
            switch npm {
            case "@ai-sdk/openai": track = .responses
            case "@ai-sdk/openai-compatible": track = .chat
            case "@ai-sdk/anthropic": track = .messages
            default: return nil
            }
            rawBase = base; token = options["apiKey"] as? String
            if let models = config["models"] as? [String: Any] {
                library = models.keys.sorted().compactMap { key in
                    let entry = models[key] as? [String: Any]
                    return entry?["id"] as? String ?? key
                }
            }
        default: return nil
        }
        var base = rawBase
        while base.hasSuffix("/") { base.removeLast() }
        if appendV1 && !base.hasSuffix("/v1") { base += "/v1" }
        let endpoint = GatewayCustomEndpoint(base: base, tracks: [track], bearerForMessages: bearer ? true : nil)
        guard (try? endpoint.validate()) != nil else { return nil }
        let secret = token.flatMap { value -> String? in
            guard !value.isEmpty, !value.contains("$"), !value.contains("{"), !value.contains("}"),
                  !["PROXY_MANAGED", "YOUR_API_KEY", "sk-xxxx"].contains(value), LocalGatewayHeader.acceptsKey(value) else { return nil }
            return value
        }
        let name = label.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 70, name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if let token, !token.isEmpty && (name.contains(token) || base.contains(token)) { return nil }
        let safe: (String) -> Bool = { text in
            if let token, !token.isEmpty && text.contains(token) { return false }
            return text.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_.:/-]{0,159}$", options: .regularExpression) == text.startIndex..<text.endIndex
        }
        if let model, !safe(model) { return nil }
        let models = Set((library + (model.map { [$0] } ?? [])).filter(safe)).sorted()
        guard models.count <= 128 else { return nil }
        return Candidate(id: stableID(app,id), client: app, name: name, endpoint: endpoint, model: model,
                         library: models, credential: secret)
    }
}

extension CCSwitchImport {
    @MainActor static func install(_ item: Candidate, manual: String, state: GatewayConfiguration,
                                  add: (String, String, GatewayCustomEndpoint) throws -> GatewayIdentity,
                                  save: (GatewayProviderTemplate) throws -> Void,
                                  remove: (UUID) throws -> Void) throws {
        if state.templates.contains(where: { $0.id == item.id }) { throw GatewayPoolError("此条 cc-switch 来源已经导入。") }
        let title = item.accountName
        guard !state.templates.contains(where: { $0.name == title }), state.templates.count < 64 else {
            throw GatewayPoolError("模板名称冲突或模板数量达到上限。")
        }
        let existing = state.identities.first { $0.provider == .custom && $0.name == title }
        let account: GatewayIdentity
        if let existing {
            guard existing.endpoint == item.endpoint else { throw GatewayPoolError("同名账号已连接到其他端点，未导入。") }
            account = existing
        } else { account = try add(title, item.secret(manual: manual), item.endpoint) }
        do {
            try save(.init(id: item.id, name: title, identity: account.id, model: item.model,
                           library: item.library.map { .init(id: $0, rate: nil) }))
        } catch {
            if existing == nil {
                do { try remove(account.id) }
                catch { throw GatewayPoolError("模板未能保存，已创建的同名账号可在账号池中核对或移除。") }
            }
            throw error
        }
    }
}
