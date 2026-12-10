import CryptoKit
import Darwin
import Foundation

/// Ask the installed CLI about its own default login. Only a label, a binding,
/// and any returned quota windows become part of Luma's account book.
struct AccountAutoSetup {
    static let providers: [AccountProvider] = [.codex, .claude, .opencode]
    struct Reading {
        let provider: AccountProvider
        let title: String
        let binding: String
        let snapshot: AccountSnapshot
        var active = true
        var managedProfileID: UUID?
    }
    enum Issue: LocalizedError {
        case signedOut, unsupported, timeout, scope
        var errorDescription: String? {
            switch self {
            case .signedOut: return "客户端尚未确认登录。"
            case .unsupported: return "当前 CLI 未返回可验证的登录状态。"
            case .timeout: return "客户端状态查询超时。"
            case .scope: return "客户端的自定义数据目录无法定位。"
            }
        }
    }

    let home: URL
    let environment: [String:String]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, environment: [String:String] = ProcessInfo.processInfo.environment) {
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
        self.environment = environment
    }

    func executable(_ provider: AccountProvider) throws -> URL {
        guard let client = DefaultClientSwitch.Client(rawValue: provider.rawValue) else { throw Issue.unsupported }
        return try DefaultClientSwitch(home: home, environment: environment).executable(client)
    }

    private func context(_ provider: AccountProvider, cli: URL) throws -> (environment: [String:String], scope: String) {
        var env = environment.filter { ["USER","LOGNAME","TMPDIR","LANG","LC_ALL","SSL_CERT_FILE","SSL_CERT_DIR"].contains($0.key) }
        let bin = cli.deletingLastPathComponent().path
        env["HOME"] = home.path
        let custom = DefaultClientSwitch(home: home, environment: environment).executablePath
        env["PATH"] = ([bin] + custom + ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]).joined(separator: ":")
        env["NO_COLOR"] = "1"
        var scope: [String] = []
        let paths: [(String,String)]
        switch provider {
        case .codex: paths = [("CODEX_HOME",".codex")]
        case .claude: paths = [("CLAUDE_CONFIG_DIR",".claude")]
        case .opencode: paths = [("XDG_DATA_HOME",".local/share"), ("XDG_CONFIG_HOME",".config")]
        default: throw Issue.unsupported
        }
        for (key, defaultPath) in paths {
            if let custom = environment[key], !custom.isEmpty {
                guard custom.hasPrefix("/"), custom.utf8.count < 4096,
                      custom.rangeOfCharacter(from: .controlCharacters) == nil else { throw Issue.scope }
                env[key] = custom
                scope.append(URL(fileURLWithPath: custom).standardizedFileURL.path)
            } else { scope.append(home.appendingPathComponent(defaultPath).path) }
        }
        if provider == .opencode, let db = environment["OPENCODE_DB"], !db.isEmpty {
            guard db.hasPrefix("/"), db.rangeOfCharacter(from: .controlCharacters) == nil else { throw Issue.scope }
            env["OPENCODE_DB"] = db
            scope.append(db)
        }
        return (env, scope.joined(separator: "\u{1F}"))
    }

    func loginCommand(_ provider: AccountProvider) throws -> String {
        let cli = try executable(provider)
        let (env, _) = try context(provider, cli: cli)
        // Start in the same neutral working directory used by the status probe.
        // Preserve TERM for interactive CLI prompts, but never serialize a secret.
        let values = env.keys.sorted().map { $0 + "=" + env[$0]! }
        let args = ["/usr/bin/env", "-i", "TERM=xterm-256color"] + values + [cli.path]
            + (provider == .codex ? ["login"] : ["auth","login"])
        return "cd " + DefaultClientSwitch.quote(home.path) + " && " + args.map(DefaultClientSwitch.quote).joined(separator: " ")
    }

    func observe(_ provider: AccountProvider) throws -> [Reading] {
        try observe(provider, includeQuota: true, managedProfileID: nil)
    }

    /// Restore the original CLI only when its currently authenticated identity
    /// still matches this previously enrolled account. No quota call is needed.
    func selectOriginal(_ profile: AccountProfile, expected: DefaultClientSwitch.Choice) throws {
        guard profile.source == .nativeLogin, [.claude, .codex].contains(profile.provider),
              let binding = profile.nativeBinding, let client = DefaultClientSwitch.Client(rawValue: profile.provider.rawValue)
        else { throw Issue.unsupported }
        let defaults = DefaultClientSwitch(home: home, environment: environment)
        try defaults.select(client, id: nil, expected: expected) {
            let readings = try observe(profile.provider, includeQuota: profile.snapshot?.quotaScopeFingerprint != nil, managedProfileID: nil)
            guard let current = readings.first(where: { $0.active && $0.binding == binding && $0.snapshot.accountFingerprint != nil }) else {
                throw AccountFailure.wrongIdentity
            }
            try QuotaProfile.verifyContinuity(current.snapshot, previous: profile.snapshot)
        }
    }

    func observeForDiscovery(_ provider: AccountProvider) throws -> [Reading] {
        let clean = DefaultClientSwitch.discoveryEnvironment(environment)
        let defaults = DefaultClientSwitch(home: home, environment: clean, forDiscovery: true)
        guard let client = DefaultClientSwitch.Client(rawValue: provider.rawValue) else { throw Issue.unsupported }
        let selection = try defaults.choice(client).current
        var env = clean
        if let selection {
            let folder = defaults.profile(selection)
            var info = stat()
            guard folder.resolvingSymlinksInPath().standardizedFileURL.path == folder.standardizedFileURL.path,
                  lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
                  info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw Issue.scope }
            for key in DefaultClientSwitch.removed(client) { env.removeValue(forKey: key) }
            env[DefaultClientSwitch.variable(client)] = folder.path
        }
        let scoped = AccountAutoSetup(home: home, environment: env)
        let readings = try scoped.observe(provider, includeQuota: false, managedProfileID: selection, discoveredCLI: defaults.executable(client))
        guard try defaults.choice(client).current == selection else { throw DefaultClientFailure.changed }
        return readings
    }

    private func observe(_ provider: AccountProvider, includeQuota: Bool, managedProfileID: UUID?, discoveredCLI: URL? = nil) throws -> [Reading] {
        let cli = try discoveredCLI ?? executable(provider)
        let (contextEnvironment, scope) = try context(provider, cli: cli)
        let env = discoveredCLI == nil ? contextEnvironment : DefaultClientSwitch.discoveryEnvironment(contextEnvironment)
        func reading(_ identity: String, title: String, note: String, quota: AccountSnapshot? = nil, active: Bool = true) -> Reading {
            let key = [provider.rawValue, scope, identity].joined(separator: "\u{1F}")
            let hash = SHA256.hash(data: Data(key.utf8)).map { String(format:"%02x",$0) }.joined()
            let fingerprint = identity.hasPrefix("user:") ? DefaultClientSwitch.Client(rawValue: provider.rawValue).flatMap {
                QuotaProfile.subscriptionFingerprint(String(identity.dropFirst(5)), for: $0)
            } : nil
            return Reading(provider: provider, title: String(title.prefix(80)), binding: hash,
                           snapshot: .init(updated: Date(), metrics: quota?.metrics ?? [], notes: [note] + (quota?.notes ?? []),
                                           accountFingerprint: fingerprint, completeQuotaWindows: quota?.completeQuotaWindows,
                                           quotaRestricted: quota?.quotaRestricted, quotaScopeFingerprint: quota?.quotaScopeFingerprint),
                           active: active, managedProfileID: managedProfileID)
        }
        do {
            switch provider {
            case .codex:
                return [try QuotaProfile.withCodexAccount(cli: cli, folder: home, timeout: 14, diagnostics: .nullDevice,
                                                        nativeEnvironment: env, profileFileCredentials: managedProfileID != nil) { account, limits in
                    if account["type"] as? String == "apiKey" {
                        return reading("local-api", title:"Codex · 本机 API 登录", note:"Codex 已报告 API Key 登录。此入口跟随本机登录，官方未提供账号标识或订阅窗口。")
                    }
                    guard account["type"] as? String == "chatgpt", let email = Self.email(account["email"]) else { throw Issue.unsupported }
                    if !includeQuota {
                        return reading("user:" + email.lowercased(), title: "Codex · " + email, note: "Codex 已确认订阅登录。")
                    }
                    let quota = try? QuotaProfile.codexLimits(limits(), now:Date(), identity:nil)
                    return reading("user:" + email.lowercased(), title:"Codex · " + email,
                                   note:quota == nil ? "Codex 已确认订阅登录；本次未取得配额窗口。" : "Codex 已确认订阅登录。",
                                   quota:quota)
                }]
            case .claude:
                let data = try DefaultClientSwitch.inspect(cli, ["auth","status","--json"], env: env, cwd: home)
                struct Status: Decodable { let loggedIn: Bool; let authMethod: String?; let email: String?; let orgId: String? }
                let status = try JSONDecoder().decode(Status.self, from: data)
                guard status.loggedIn else { throw Issue.signedOut }
                if let email = Self.email(status.email) {
                    let org = status.orgId ?? ""
                    guard org.utf8.count <= 256, org.rangeOfCharacter(from:.controlCharacters) == nil else { throw Issue.unsupported }
                    return [reading("user:" + email.lowercased() + "|" + org, title:"Claude Code · " + email,
                                   note:"官方 CLI 已确认当前登录。实时用量窗口可从独立档案的 Claude 状态栏事件采集。")]
                }
                guard let method = status.authMethod, ["api_key","api_key_helper","third_party","oauth_token","claude.ai","oauth"].contains(method) else { throw Issue.unsupported }
                return [reading("local:" + method, title:"Claude Code · 本机登录", note:"官方 CLI 已确认登录方式 " + method + "。此入口跟随本机客户端，未返回可绑定的身份或配额。")]
            case .opencode:
                // Newer clients list connections as JSON. 1.x lists the number of stored
                // credentials separately from credentials provided by environment variables.
                let structured = try? DefaultClientSwitch.inspect(cli, ["auth","list","--format","json","--standalone"], env:env, cwd:home)
                if let structured, let connections = try? DefaultClientSwitch.nativeAccounts(structured) {
                    guard !connections.isEmpty else { throw Issue.signedOut }
                    // This ID belongs to the CLI, and only its hash enters the account book.
                    return connections.map { connection in
                        let base = connection.provider + " · " + connection.label
                        return reading("connection:" + connection.id, title: "OpenCode · " + base,
                                       note: connection.active ? "官方 CLI 已登记此连接，当前用于该服务商。" : "官方 CLI 已登记此连接。", active: connection.active)
                    }
                }

                // The text-only command belongs to 1.x. On newer releases a plain
                // auth list may launch or attach to the user's background service.
                if let version = try? DefaultClientSwitch.inspect(cli, ["--version"], env: env, cwd: home, seconds: 4),
                   OpenCodeVersion.major(String(decoding: version, as: UTF8.self)) == 2 { throw Issue.unsupported }
                let text = try DefaultClientSwitch.inspect(cli, ["auth","list"], env:env, cwd:home)
                let output = String(decoding:text,as:UTF8.self)
                guard let range = output.range(of: #"(?i)\b[0-9]{1,5} credentials?\b"#, options:.regularExpression),
                          let n = Int(output[range].prefix(while: { $0.isNumber })) else { throw Issue.unsupported }
                guard n > 0 else { throw Issue.signedOut }
                return [reading("local:connections", title:"OpenCode · 本机服务商",
                               note:"官方 CLI 已确认 " + String(n) + " 个已保存的服务商登录。此入口跟随当前客户端；OpenCode Go 的订阅额度需连接对应的 Go Key。")]
            default: throw Issue.unsupported
            }
        } catch ProfileQuotaError.login { throw Issue.signedOut }
          catch DefaultClientFailure.login { throw Issue.signedOut }
          catch DefaultClientFailure.timeout { throw Issue.timeout }
          catch ProfileQuotaError.timeout { throw Issue.timeout }
    }

    private static func email(_ value: Any?) -> String? {
        guard let email = value as? String, email.utf8.count <= 254, email.contains("@"),
              email.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else { return nil }
        return email
    }
}
