import CryptoKit
import Darwin
import Foundation

struct MCPAutoSetup {
    enum Client: String, CaseIterable, Identifiable {
        case codex, claude, opencode, gemini
        var id: Self { self }
        var title: String {
            switch self {
            case .codex: return "Codex"
            case .claude: return "Claude Code"
            case .opencode: return "OpenCode"
            case .gemini: return "Gemini CLI"
            }
        }
    }
    enum State: Equatable {
        case available, registered, absent, conflict, unavailable(String)
        var label: String {
            switch self {
            case .available: return "可接入"
            case .registered: return "已登记"
            case .absent: return "未检测到 CLI"
            case .conflict: return "同名配置需核对"
            case .unavailable(let reason): return reason
            }
        }
    }
    struct Row: Identifiable, Equatable {
        let client: Client
        let file: String
        let state: State
        fileprivate let revision: Data?
        var id: Client { client }
    }
    let home: URL
    let environment: [String:String]
    let executable: String?
    let binaryDirectories: [String]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, environment: [String:String] = ProcessInfo.processInfo.environment,
         executable: String? = MCPAutoSetup.installedLuma(), binaryDirectories: [String]? = nil) {
        self.home = home.standardizedFileURL.resolvingSymlinksInPath()
        self.environment = environment
        self.executable = executable
        let dirs = [home.appendingPathComponent(".local/bin").path, home.appendingPathComponent(".opencode/bin").path,
                    home.appendingPathComponent(".bun/bin").path,"/opt/homebrew/bin","/usr/local/bin",
                    "/Applications/Codex.app/Contents/Resources"]
        self.binaryDirectories = binaryDirectories ?? (dirs + (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") })
    }
    static func installedLuma() -> String? {
        // A Cask binary invoked via its CLI symlink can have a bundle-less
        // Bundle.main. Identify the running image, then verify its enclosing app.
        var bytes = [CChar](repeating: 0, count: 4096)
        guard proc_pidpath(getpid(), &bytes, UInt32(bytes.count)) > 0 else { return nil }
        let current = URL(fileURLWithPath: String(cString: bytes)).resolvingSymlinksInPath().standardizedFileURL
        let app = current.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let bundle = Bundle(url: app), bundle.bundleIdentifier == "org.lumaworkbench.DailyMac",
              bundle.executableURL?.resolvingSymlinksInPath().standardizedFileURL.path == current.path else { return nil }
        let real = current.path
        let fm = FileManager.default
        for link in ["/opt/homebrew/bin/luma-mac-cli", "/usr/local/bin/luma-mac-cli"] {
            if URL(fileURLWithPath: link).resolvingSymlinksInPath().path == real, fm.isExecutableFile(atPath: link) { return link }
        }
        for directory in ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path] {
            if real == directory + "/Luma.app/Contents/MacOS/Luma" { return real }
        }
        return nil
    }

    func inspect(_ client: Client) -> Row {
        do { return try plan(client, remove: false).0 }
        catch { return Row(client: client, file: "", state: .unavailable((error as? CatalogFailure)?.message ?? "配置不可读或格式不受支持"), revision: nil) }
    }

    func apply(_ reviewed: Row, remove: Bool) throws -> Row {
        let (current, change) = try plan(reviewed.client, remove: remove)
        guard current.file == reviewed.file else { throw CatalogFailure("配置位置已变化，请刷新。") }
        if (!remove && current.state == .registered) || (remove && current.state == .available) { return current }
        guard current == reviewed, let change else { throw CatalogFailure("配置已变化，请重新检查后再操作。") }
        try AgentToolCatalog.apply(change)
        let verified = inspect(reviewed.client)
        guard verified.state == (remove ? .available : .registered) else { throw CatalogFailure("客户端配置再次变化，请刷新核对。") }
        return verified
    }

    private func cli(_ client: Client) -> URL? {
        for dir in binaryDirectories {
            let file = URL(fileURLWithPath: dir).appendingPathComponent(client.rawValue)
            if FileManager.default.isExecutableFile(atPath: file.path),
               (try? file.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { return file }
        }
        return nil
    }
    private func relative(_ key: String, fallback: String) throws -> String {
        guard let custom = environment[key], !custom.isEmpty else { return fallback }
        if custom == home.path { return "" }
        guard custom.hasPrefix(home.path + "/"), !custom.pathComponentsUnsafe else {
            throw CatalogFailure(key + " 指向个人目录以外或不规范的位置，请在客户端中核对。")
        }
        return String(custom.dropFirst(home.path.count + 1)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }
    private func location(_ client: Client) throws -> String {
        switch client {
        case .codex:
            let dir = try relative("CODEX_HOME", fallback: ".codex")
            return (dir.isEmpty ? "" : dir + "/") + "config.toml"
        case .claude:
            let dir = try relative("CLAUDE_CONFIG_DIR", fallback: "")
            return dir.isEmpty ? ".claude.json" : dir + "/.claude.json"
        case .gemini:
            let dir = try relative("GEMINI_CLI_HOME", fallback: "")
            return (dir.isEmpty ? "" : dir + "/") + ".gemini/settings.json"
        case .opencode:
            // A separate override may shadow this section. Never change two independently-owned layers.
            guard ["OPENCODE_CONFIG","OPENCODE_CONFIG_CONTENT","OPENCODE_CONFIG_DIR"].allSatisfy({ environment[$0]?.isEmpty != false }) else {
                throw CatalogFailure("OpenCode 启用了自定义配置覆盖，请核对生效位置。")
            }
            let dir = try relative("XDG_CONFIG_HOME", fallback: ".config")
            let prefix = (dir.isEmpty ? "" : dir + "/") + "opencode/"
            let candidates = ["opencode.json","opencode.jsonc","config.json"].filter { name in
                var info = stat()
                return lstat(home.appendingPathComponent(prefix + name).path, &info) == 0
            }
            guard candidates.count <= 1 else { throw CatalogFailure("OpenCode 有多份用户配置，需先核对优先级。") }
            return prefix + (candidates.first ?? "opencode.json")
        }
    }

    private func plan(_ client: Client, remove: Bool) throws -> (Row, AgentToolCatalog.Change?) {
        guard let binary = cli(client) else { return (.init(client:client,file:"",state:.absent,revision:nil),nil) }
        let path = try location(client)
        let file = home.appendingPathComponent(path).path
        guard let executable else {
            return (.init(client:client,file:file,state:.unavailable("请从已安装的 Luma 打开"),revision:nil),nil)
        }
        let prior = try AgentToolCatalog.configSnapshot(root: home, relativePath: path)
        let revision = prior.map { Data(SHA256.hash(data: $0)) }
        let state: State
        let next: Data?
        if client == .codex {
            (state, next) = try codex(prior, executable: executable, binary: binary, remove: remove)
        } else {
            let environment = ["LUMA_MCP_REGISTRATION": "user-v1"]
            var keyPath = ["mcpServers","luma"]
            var entry: [String: Any] = ["command": executable, "args": ["mcp"], "env": environment]
            if client == .opencode {
                let major = try openCodeMajor(binary)
                keyPath = major == 1 ? ["mcp","luma"] : ["mcp","servers","luma"]
                entry = ["type":"local","command":[executable,"mcp"],"environment":environment]
            } else if client == .claude { entry["type"] = "stdio" }
            let json = try MCPAutoSetupJSON(prior ?? Data("{}".utf8), jsonc: client != .claude)
            let edit = try json.edit(path: keyPath, entry: entry, remove: remove)
            state = edit.conflict ? .conflict : edit.managed ? .registered : .available
            next = edit.replacement
        }
        let row = Row(client: client, file: file, state: state, revision: revision)
        guard let next else { return (row,nil) }
        return (row,.init(root: home, path: path, original: prior, replacement: next, source: nil, review: file,
                          remove: remove, skillContents: nil))
    }

    private func codex(_ prior: Data?, executable: String, binary: URL, remove: Bool) throws -> (State, Data?) {
        guard let text = String(data: prior ?? Data(), encoding: .utf8) else { throw CatalogFailure("Codex 配置编码无法识别。") }
        let marker = "# >>> Luma local MCP v1 >>>"
        let block = marker + "\n[mcp_servers.luma]\ncommand = " + AgentClientConfig.quoted(executable) + "\nargs = [\"mcp\"]\n# <<< Luma local MCP v1 <<<\n"
        let newline = text.isEmpty || text.hasSuffix("\n") ? "" : "\n"
        if text.contains(marker) {
            guard text.components(separatedBy: marker).count == 2, let range = text.range(of: block),
                  range.lowerBound == text.startIndex || text[text.index(before: range.lowerBound)] == "\n" else { return (.conflict,nil) }
            let tail = text[range.upperBound...].split(separator: "\n").map { $0.trimmingCharacters(in:.whitespaces) }.first { !$0.isEmpty && !$0.hasPrefix("#") }
            guard tail == nil || tail!.hasPrefix("[") else { return (.conflict,nil) }
            var remaining = text
            remaining.removeSubrange(range)
            // The parser also detects dotted keys, quoted table names and later nested table overrides.
            guard try validCodex(text, binary: binary, expectsLuma: true),
                  try validCodex(remaining, binary: binary, expectsLuma: false) else { return (.conflict,nil) }
            return (.registered,remove ? Data(remaining.utf8) : nil)
        }
        let candidate = text + newline + block
        guard try validCodex(text, binary: binary, expectsLuma: false),
              try validCodex(candidate, binary: binary, expectsLuma: true) else { return (.conflict,nil) }
        return (.available,remove ? nil : Data(candidate.utf8))
    }

    /// Only the CLI's parser and version command run, with a private home, working directory and environment.
    /// The list operation parses config but never launches registered servers.
    private func validCodex(_ text: String, binary: URL, expectsLuma: Bool) throws -> Bool {
        try inScratch { scratch in
            try Data(text.utf8).write(to: scratch.appendingPathComponent("config.toml"))
            let list = try run(binary, ["mcp","list","--json"], at: scratch, capture: false)
            guard list.status == 0 else { return false }
            let get = try run(binary, ["mcp","get","luma","--json"], at: scratch, capture: false)
            return (get.status == 0) == expectsLuma
        }
    }

    private func openCodeMajor(_ binary: URL) throws -> Int {
        try inScratch { scratch in
            let response = try run(binary, ["--version"], at: scratch, capture: true)
            guard response.status == 0, let major = OpenCodeVersion.major(response.text) else {
                throw CatalogFailure("无法确认 OpenCode 的配置版本。")
            }
            return major
        }
    }
    private func inScratch<T>(_ work: (URL) throws -> T) throws -> T {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("luma-mcp-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try work(scratch)
    }
    private func run(_ cli: URL, _ args: [String], at scratch: URL, capture: Bool) throws -> (status: Int32, text: String) {
        let process = Process()
        process.executableURL = cli; process.arguments = args; process.currentDirectoryURL = scratch
        process.environment = ["HOME":scratch.path,"CFFIXED_USER_HOME":scratch.path,"CODEX_HOME":scratch.path,
            "XDG_CONFIG_HOME":scratch.path,"XDG_DATA_HOME":scratch.path,"XDG_CACHE_HOME":scratch.path,"XDG_STATE_HOME":scratch.path,
            "OPENCODE_DISABLE_AUTOUPDATE":"true","PATH":([cli.deletingLastPathComponent().path]+binaryDirectories+["/usr/bin","/bin"]).joined(separator:":")]
        process.standardInput = FileHandle.nullDevice; process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = capture ? pipe.fileHandleForWriting : FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        try process.run()
        if done.wait(timeout: .now() + 8) == .timedOut {
            if process.isRunning { process.terminate() }
            if done.wait(timeout: .now() + 1) == .timedOut, process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw CatalogFailure("读取客户端配置超时。")
        }
        try pipe.fileHandleForWriting.close()
        let data = capture ? try pipe.fileHandleForReading.read(upToCount: 1024) : nil
        return (process.terminationStatus, String(decoding: data ?? Data(), as: UTF8.self))
    }
}

private extension String {
    var pathComponentsUnsafe: Bool {
        contains("\0") || contains("\n") || split(separator: "/").contains { $0 == ".." || $0 == "." }
    }
}
