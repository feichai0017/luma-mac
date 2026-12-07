import Darwin
import Foundation

extension DefaultClientSwitch {
    struct Identity { let detail: String; var binding: String? }
    struct NativeAccount: Decodable, Hashable, Identifiable {
        var provider: String
        var key: String
        var label: String
        var active: Bool
        var id: String { provider + "/" + key }
    }

    /// Read a bounded, noninteractive CLI response. Retain stdout only and never pass credentials as arguments.
    static func inspect(_ binary: URL, _ arguments: [String], env: [String:String], cwd: URL, seconds: Double = 12) throws -> Data {
        let process = Process(), pipe = Pipe()
        process.executableURL = binary; process.arguments = arguments
        process.currentDirectoryURL = cwd; process.environment = env
        process.standardInput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        defer {
            if process.isRunning { process.terminate() }
            try? pipe.fileHandleForReading.close()
        }
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        var out = Data(), buffer = [UInt8](repeating:0, count:8192)
        let fd = pipe.fileHandleForReading.fileDescriptor
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            var events = pollfd(fd:fd, events:Int16(POLLIN), revents:0)
            let status = poll(&events,1,120)
            if status == 0 || (status < 0 && errno == EINTR) { continue }
            guard status > 0 else { throw DefaultClientFailure.unavailable }
            let count = Darwin.read(fd,&buffer,buffer.count)
            if count == 0 {
                // A process can close stdout before exiting.
                while process.isRunning && ProcessInfo.processInfo.systemUptime < deadline {
                    try Task.checkCancellation(); Thread.sleep(forTimeInterval:0.025)
                }
                guard !process.isRunning else { throw DefaultClientFailure.timeout }
                guard process.terminationStatus == 0 else { throw DefaultClientFailure.login }
                return out
            }
            if count < 0 && errno == EINTR { continue }
            guard count > 0, out.count + count <= 256 * 1024 else { throw DefaultClientFailure.unavailable }
            out.append(contentsOf:buffer.prefix(count))
        }
        throw DefaultClientFailure.timeout
    }

    func identity(_ client: Client, id: UUID) throws -> Identity {
        let path = try executable(client), folder = try ensureProfile(id)
        switch client {
        case .codex:
            guard let email = try QuotaProfile.codexLoginIdentity(cli:path, folder:folder) else {
                return .init(detail:"Codex 已确认 API Key 登录，官方状态未提供账户名称。",binding:"codex-api-key")
            }
            return .init(detail:email, binding:email.lowercased())
        case .claude:
            let bytes = try Self.inspect(path, ["auth","status","--json"], env:environment(client,profile:folder), cwd:folder)
            struct Result: Decodable { var loggedIn: Bool; var authMethod: String?; var email: String?; var orgId: String?; var apiKeySource: String? }
            let value = try JSONDecoder().decode(Result.self,from:bytes)
            if value.loggedIn && value.authMethod == "api_key" && value.apiKeySource == "ANTHROPIC_API_KEY" {
                return .init(detail:"Claude Code 已确认档案里的 API Key 登录，官方状态未提供账户名称。",binding:"claude-api-key")
            }
            guard value.loggedIn, let email = value.email, let method = value.authMethod,
                  ["claude.ai","oauth_token","oauth"].contains(method), Self.safeField(email) else { throw DefaultClientFailure.login }
            return .init(detail:email, binding:email.lowercased() + "|" + (value.orgId ?? ""))
        case .opencode:
            var env = environment(client,profile:folder)
            env["NO_COLOR"] = "1"
            let bytes = try Self.inspect(path, ["auth","list"], env:env, cwd:folder)
            let output = String(decoding:bytes,as:UTF8.self)
            guard output.range(of:#"(?i)\b[1-9][0-9]* credentials?\b"#,options:.regularExpression) != nil else { throw DefaultClientFailure.login }
            return .init(detail:"官方 CLI 已确认档案有已存登录，1.x 未报告账户身份。",binding:nil)
        }
    }
    private static func safeField(_ str: String) -> Bool {
        !str.isEmpty && str.utf8.count <= 256 && str.rangeOfCharacter(from:.controlCharacters) == nil
    }
    private func nativeEnvironment() -> [String:String] {
        // Respect the installation's configured local storage, without targeting a remote server.
        var env = ProcessInfo.processInfo.environment.filter {
            ["HOME","PATH","USER","LOGNAME","TMPDIR","LANG","LC_ALL","XDG_DATA_HOME","XDG_STATE_HOME","XDG_CONFIG_HOME","OPENCODE_DB"].contains($0.key)
        }
        env["HOME"] = home.path
        return env
    }
    func nativeAccounts() throws -> [NativeAccount] {
        let file = try executable(.opencode)
        let raw = try Self.inspect(file,["auth","list","--format","json"],env:nativeEnvironment(),cwd:home)
        return try Self.nativeAccounts(raw)
    }
    static func nativeAccounts(_ raw: Data) throws -> [NativeAccount] {
        struct Integration: Decodable {
            struct Connection: Decodable { var type: String; var id: String?; var label: String? }
            var id: String; var connections: [Connection]
        }
        return try JSONDecoder().decode([Integration].self, from:raw).flatMap { row -> [NativeAccount] in
            guard safeField(row.id), !row.id.hasPrefix("-") else { throw DefaultClientFailure.unavailable }
            return try row.connections.filter { $0.type == "credential" }.enumerated().map { index, item in
                guard let id = item.id, let label = item.label, safeField(id), !id.hasPrefix("-"), safeField(label) else {
                    throw DefaultClientFailure.unavailable
                }
                return .init(provider:row.id,key:id,label:label,active:index == 0)
            }
        }
    }
    func switchNative(_ selected: NativeAccount, expecting previous: String) throws -> [NativeAccount] {
        let current = try nativeAccounts()
        guard current.contains(where: { $0.id == selected.id }), current.contains(where: { $0.provider == selected.provider && $0.key == previous && $0.active }) else {
            throw DefaultClientFailure.changed
        }
        let binary = try executable(.opencode)
        _ = try Self.inspect(binary, ["auth","switch",selected.provider,selected.key],env:nativeEnvironment(),cwd:home)
        let after = try nativeAccounts()
        guard after.contains(where: { $0.id == selected.id && $0.active }) else { throw DefaultClientFailure.unavailable }
        return after
    }
}
