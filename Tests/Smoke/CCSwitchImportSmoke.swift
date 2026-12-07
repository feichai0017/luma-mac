import Foundation
import SQLite3

private final class ImportSecrets: GatewaySecrets {
    var entries = [UUID: String]()
    func insert(_ secret: String, id: UUID) throws { entries[id] = secret }
    func read(_ id: UUID, interactive: Bool) throws -> String? { entries[id] }
    func remove(_ id: UUID) throws { entries.removeValue(forKey: id) }
}

@main struct CCSwitchImportSmoke {
    @MainActor static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("luma-cc-fixture-" + UUID().uuidString).resolvingSymlinksInPath()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        let path = folder.appendingPathComponent("cc-switch.db")
        let secret = "fixture-" + UUID().uuidString
        var db: OpaquePointer?
        precondition(sqlite3_open(path.path, &db) == SQLITE_OK)
        let definition = "CREATE TABLE providers(id TEXT NOT NULL, app_type TEXT NOT NULL, name TEXT NOT NULL, settings_config TEXT NOT NULL, meta TEXT NOT NULL DEFAULT '{}', PRIMARY KEY(id,app_type))"
        precondition(sqlite3_exec(db, definition, nil,nil,nil) == SQLITE_OK)
        let toml = """
        model_provider = "custom"
        model = "model-a"
        [model_providers.custom]
        base_url = "https://example.invalid/v1"
        wire_api = "responses"
        requires_openai_auth = true
        """
        let configs: [(String, String, [String: Any])] = [
            ("a","claude",["env":["ANTHROPIC_MODEL":"haiku","ANTHROPIC_BASE_URL":"https://example.invalid/anthropic","ANTHROPIC_AUTH_TOKEN":secret]]),
            ("a","codex",["auth":["OPENAI_API_KEY":secret],"config":toml]),
            ("b","opencode",["npm":"@ai-sdk/openai-compatible","options":["apiKey":secret,"baseURL":"https://chat.example.invalid/v1"],"models":["one":[:],"display":["id":"two"]]]),
            ("skip","grok",[:]),
            ("bad","codex",["config":toml + "\n[model_providers.custom.auth]\ncommand = \"anything\""]),
            ("bad-url","claude",["env":["ANTHROPIC_BASE_URL":"https://example.invalid?token=key"]])
        ]
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (id, app, config) in configs {
            var cursor: OpaquePointer?
            precondition(sqlite3_prepare_v2(db, "INSERT INTO providers VALUES (?,?,?,?,'{}')", -1, &cursor,nil) == SQLITE_OK)
            let wire = String(decoding: try JSONSerialization.data(withJSONObject: config), as: UTF8.self)
            for (i, string) in [id, app, "Import " + app, wire].enumerated() {
                precondition(sqlite3_bind_text(cursor, Int32(i + 1), string, -1, transient) == SQLITE_OK)
            }
            precondition(sqlite3_step(cursor) == SQLITE_DONE)
            sqlite3_finalize(cursor)
        }
        precondition(sqlite3_close(db) == SQLITE_OK)
        let report = try CCSwitchImport.read(path), repeated = try CCSwitchImport.read(path)
        precondition(!report.limited && report.candidates.count == 3 && report.skipped == 3)
        precondition(Set(report.candidates.map(\.id)).count == 3 && report.candidates.map(\.id) == repeated.candidates.map(\.id))
        let claude = report.candidates.first { $0.client == "claude" }!, codex = report.candidates.first { $0.client == "codex" }!
        let chat = report.candidates.first { $0.client == "opencode" }!
        precondition(claude.endpoint.base == "https://example.invalid/anthropic/v1" && claude.endpoint.bearerForMessages == true)
        precondition(codex.endpoint.tracks == [.responses] && codex.model == "model-a" && chat.library == ["one","two"])
        let suite = "org.lumaworkbench.fixture." + UUID().uuidString, defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = ImportSecrets(), pool = GatewayPool(defaults: defaults, vault: secrets)
        func apply(_ input: CCSwitchImport.Candidate, fail: Bool = false) throws {
            try CCSwitchImport.install(input, manual: "", state: pool.state, add: { try pool.add(name: $0, provider: .custom, secret: $1, endpoint: $2) },
                save: { if fail { throw GatewayPoolError("fixture") }; try pool.saveTemplate($0) },
                remove: { try pool.removeIdentity($0) })
        }
        try apply(claude)
        do { try apply(claude); preconditionFailure("duplicate template") } catch {}
        do { try apply(chat, fail: true); preconditionFailure("save rollback") } catch {}
        precondition(pool.state.identities.count == 1 && pool.state.templates.count == 1 && secrets.entries.count == 1 && pool.state.active == nil)
        let metadata = try JSONEncoder().encode(pool.state)
        precondition(metadata.range(of: Data(secret.utf8)) == nil && secrets.entries.values.first == secret)
        print("PASS cc-switch v4 SQLite Claude, Codex, OpenCode schema; protocols, models, deterministic IDs, metadata-only persistence, no activation, duplicate and partial-write rollback")
    }
}
