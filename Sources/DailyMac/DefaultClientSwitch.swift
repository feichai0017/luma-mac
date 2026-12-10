import Darwin
import Foundation

enum DefaultClientFailure: LocalizedError {
    case unsafe, changed, missing, login, timeout, terminal, unavailable
    var errorDescription: String? {
        switch self {
        case .unsafe: return "目标路径的所有者、权限或文件类型无法核实。可在自己的 shell 配置中手动添加页面所列 PATH。"
        case .changed: return "配置已被其他程序更改，请刷新后重试。"
        case .missing: return "没有找到该客户端的可执行程序。"
        case .login: return "官方客户端未确认该档案已登录。请先在此档案完成官方登录。"
        case .timeout: return "官方客户端检查超时，保留原先的默认档案。"
        case .terminal: return "终端未接受命令。"
        case .unavailable: return "当前客户端没有提供可核对的账号信息。"
        }
    }
}

/// The shell hook changes command lookup only. The original program owns credentials,
/// token rotation, project policy and history for the directory supplied on each new invocation.
struct DefaultClientSwitch {
    enum Client: String, CaseIterable { case codex, claude, opencode }
    enum ShellFile: String, CaseIterable {
        case zsh = ".zshrc", bashLogin = ".bash_profile", bash = ".bashrc", fish = ".config/fish/config.fish"
        var title: String { self == .fish ? "Fish · config.fish" : rawValue }
    }
    struct Choice: Equatable { var current: UUID?; var previous: UUID? }
    let home: URL
    let environmentConfigHome: String?
    let executablePath: [String]
    private let packageBins: [URL]
    private let forDiscovery: Bool
    let nodeVersions: URL
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment, forDiscovery: Bool = false) {
        self.forDiscovery = forDiscovery
        let environment = forDiscovery ? Self.discoveryEnvironment(environment) : environment
        // Keep paths in the launchers stable across restarts, including /tmp ↔ /private/tmp.
        func canonical(_ url: URL) -> URL {
            if let path = realpath(url.path,nil) {
                defer { free(path) }
                return URL(fileURLWithPath:String(cString:path),isDirectory:true)
            }
            let parent = url.deletingLastPathComponent()
            guard parent.path != url.path else { return url }
            return canonical(parent).appendingPathComponent(url.lastPathComponent,isDirectory:true)
        }
        self.home = canonical(home)
        let wrapperDirectory = self.home.appendingPathComponent("Library/Application Support/Luma/ClientDefaults/bin").path
        executablePath = (environment["PATH"] ?? "").split(separator: ":").map(String.init).filter { path in
            path.hasPrefix("/") && path.rangeOfCharacter(from: .controlCharacters) == nil &&
                URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path != wrapperDirectory
        }
        func absolute(_ key: String) -> URL? {
            guard let value = environment[key], value.hasPrefix("/"), value.count < 4096,
                  value.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
            return URL(fileURLWithPath: value, isDirectory: true).standardizedFileURL
        }
        let nvm = absolute("NVM_DIR") ?? self.home.appendingPathComponent(".nvm")
        nodeVersions = nvm.appendingPathComponent("versions/node")
        packageBins = ["UV_TOOL_BIN_DIR","PNPM_HOME","NVM_BIN","GOBIN"].compactMap(absolute)
            + ["NPM_CONFIG_PREFIX","npm_config_prefix","BUN_INSTALL","CARGO_HOME"].compactMap { absolute($0)?.appendingPathComponent("bin") }
        if let path = environment["XDG_CONFIG_HOME"], path.hasPrefix(home.path + "/") {
            environmentConfigHome = self.home.path + String(path.dropFirst(home.path.count))
        } else {
            environmentConfigHome = environment["XDG_CONFIG_HOME"]
        }
    }
    var root: URL { home.appendingPathComponent("Library/Application Support/Luma/ClientDefaults") }
    var profiles: URL { root.deletingLastPathComponent().appendingPathComponent("QuotaProfiles") }
    var bin: URL { root.appendingPathComponent("bin") }
    func profile(_ id: UUID) -> URL { profiles.appendingPathComponent(id.uuidString.lowercased()) }
    static func quote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    func pathLine(_ shell: ShellFile) -> String {
        if shell == .fish {
            let escaped = bin.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "'", with: "\\'")
            return "fish_add_path --path --move '" + escaped + "'"
        }
        return "export PATH=" + Self.quote(bin.path) + ":\"$PATH\""
    }
    private func block(_ shell: ShellFile) -> String {
        let command: String
        if shell == .fish {
            command = "if status is-interactive\n    " + pathLine(shell) + "\nend"
        } else {
            command = "case \":$PATH:\" in\n  *" + Self.quote(":" + bin.path + ":") +
                "*) ;;\n  *) " + pathLine(shell) + " ;;\nesac"
        }
        return "\n# >>> Luma CLI defaults >>>\n" + command + "\n# <<< Luma CLI defaults <<<\n"
    }

    /// Read only regular, owned files. Never follow a last-component symlink or open a FIFO.
    func contents(_ file: URL, limit: Int = 2 * 1024 * 1024) throws -> Data? {
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw DefaultClientFailure.unsafe }
        let handle = FileHandle(fileDescriptor:fd, closeOnDealloc:true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFREG,
              info.st_mode & 0o022 == 0, info.st_nlink == 1, info.st_size <= limit else { throw DefaultClientFailure.unsafe }
        var data = Data()
        while let part = try handle.read(upToCount: min(65536, limit + 1 - data.count)), !part.isEmpty {
            data.append(part)
            guard data.count <= limit else { throw DefaultClientFailure.unsafe }
        }
        try handle.close()
        return data
    }

    /// Replace by exchange so an intervening atomic editor save is detected before discarding it.
    func replace(_ file: URL, expected: Data?, with data: Data, mode: mode_t = 0o600) throws {
        let scratch = file.deletingLastPathComponent().appendingPathComponent(".luma-default-" + UUID().uuidString)
        var unlinkScratch = true
        defer { if unlinkScratch { _ = unlink(scratch.path) } }
        guard try contents(file) == expected else { throw DefaultClientFailure.changed }
        if expected != nil {
            guard copyfile(file.path, scratch.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_EXCL | COPYFILE_NOFOLLOW)) == 0
            else { throw DefaultClientFailure.unsafe }
        }
        let flags = expected == nil ? O_CREAT | O_EXCL : O_TRUNC
        let fd = open(scratch.path, O_WRONLY | O_CLOEXEC | O_NOFOLLOW | flags, mode)
        guard fd >= 0 else { throw DefaultClientFailure.unsafe }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try h.write(contentsOf: data)
        try h.synchronize()
        try h.close()
        guard renamex_np(scratch.path, file.path, UInt32(expected == nil ? RENAME_EXCL : RENAME_SWAP)) == 0
        else { throw DefaultClientFailure.changed }
        if let expected, (try? contents(scratch)) != expected {
            guard renamex_np(scratch.path, file.path, UInt32(RENAME_SWAP)) == 0 else {
                // Keep the displaced file if another writer prevents reversing the exchange.
                unlinkScratch = false
                throw DefaultClientFailure.changed
            }
            throw DefaultClientFailure.changed
        }
    }
    func privateDirectory(_ url: URL) throws {
        // Existing global Library/Application Support ancestors can be 0755; all Luma-owned endpoints must be private.
        guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path else { throw DefaultClientFailure.unsafe }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        var info = stat()
        guard lstat(url.path,&info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR,
              info.st_mode & 0o077 == 0 else { throw DefaultClientFailure.unsafe }
    }
    private func locked<T>(_ action: () throws -> T) throws -> T {
        try privateDirectory(root)
        let fd = open(root.appendingPathComponent("switch.lock").path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw DefaultClientFailure.unsafe }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(), info.st_nlink == 1,
              info.st_mode & 0o077 == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw DefaultClientFailure.changed }
        defer { flock(fd, LOCK_UN) }
        return try action()
    }
    func startupFile(_ shell: ShellFile) -> URL {
        if shell == .fish, let setting = environmentConfigHome, setting.hasPrefix("/") {
            return URL(fileURLWithPath: setting, isDirectory: true).appendingPathComponent("fish/config.fish")
        }
        if shell == .bashLogin {
            for name in [".bash_profile", ".bash_login", ".profile"] {
                let url = home.appendingPathComponent(name)
                var info = stat()
                if lstat(url.path,&info) == 0 { return url }
            }
        }
        return home.appendingPathComponent(shell.rawValue)
    }
    // Fish keeps its startup file below a configurable directory. Check each parent
    // before opening the file so a dotfiles symlink cannot redirect an edit outside home.
    private func hasStartupDirectory(_ file: URL, create: Bool) throws -> Bool {
        let parent = file.deletingLastPathComponent()
        if parent.path == home.path { return true }
        guard parent.path.hasPrefix(home.path + "/"), !parent.pathComponents.contains(".."), !parent.pathComponents.contains(".") else {
            throw DefaultClientFailure.unsafe
        }
        var folder = home
        for name in parent.pathComponents.dropFirst(home.pathComponents.count) {
            folder.appendPathComponent(name)
            var info = stat()
            if lstat(folder.path, &info) < 0 {
                guard errno == ENOENT else { throw DefaultClientFailure.unsafe }
                guard create else { return false }
                if mkdir(folder.path, 0o700) != 0, errno != EEXIST { throw DefaultClientFailure.unsafe }
                guard lstat(folder.path, &info) == 0 else { throw DefaultClientFailure.unsafe }
            }
            guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o022 == 0 else {
                throw DefaultClientFailure.unsafe
            }
        }
        return true
    }
    private var originMarker: Data { Data("# Luma created this shell file.\n".utf8) }
    func hasHook(_ shell: ShellFile) throws -> Bool {
        let file = startupFile(shell)
        guard try hasStartupDirectory(file, create: false), let data = try contents(file) else { return false }
        return data.range(of: Data(block(shell).utf8)) != nil
    }
    private func removeCreatedFile(_ file: URL, expected: Data) throws {
        let saved = file.deletingLastPathComponent().appendingPathComponent(".luma-default-" + UUID().uuidString)
        guard renamex_np(file.path,saved.path,UInt32(RENAME_EXCL)) == 0 else { throw DefaultClientFailure.changed }
        guard (try? contents(saved)) == expected else {
            _ = renamex_np(saved.path,file.path,UInt32(RENAME_EXCL))
            throw DefaultClientFailure.changed
        }
        guard unlink(saved.path) == 0 else { throw DefaultClientFailure.unsafe }
    }
    func setup(_ shell: ShellFile, enabled: Bool) throws {
        try locked {
            if enabled { try ensureLaunchers() }
            let file = startupFile(shell)
            guard try hasStartupDirectory(file, create: enabled) else { return }
            let original = try contents(file)
            var data = original ?? Data()
            let blockData = Data(block(shell).utf8)
            if let range = data.range(of: blockData) {
                guard !enabled else { return }
                data.removeSubrange(range)
                if data.starts(with:originMarker) {
                    data.removeFirst(originMarker.count)
                    if data.isEmpty, let original { try removeCreatedFile(file,expected:original); return }
                }
            } else {
                guard data.range(of: Data("# >>> Luma CLI defaults >>>".utf8)) == nil else { throw DefaultClientFailure.changed }
                guard enabled else { return }
                if original == nil { data.append(originMarker) }
                data.append(blockData)
            }
            try replace(file, expected: original, with: data)
        }
    }
    func ensureProfile(_ id: UUID) throws -> URL {
        let url = profile(id)
        try privateDirectory(url)
        return url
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

    // GUI discovery can inherit a transient project PATH when Luma was started by an npm script or virtualenv.
    static func discoveryEnvironment(_ environment: [String: String]) -> [String: String] {
        var clean = environment
        clean["PATH"] = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
            .filter { usableDiscoveryDirectory($0) }.joined(separator: ":")
        return clean
    }

    private static func usableDiscoveryDirectory(_ path: String) -> Bool {
        guard path.hasPrefix("/"), path.utf8.count < 4096, path.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        for dir in Set([url, url.resolvingSymlinksInPath().standardizedFileURL]) {
            let padded = dir.path + "/"
            if padded.contains("/node_modules/.bin/") || padded.contains("/.venv/") || padded.contains("/venv/bin/") { return false }
            if dir.lastPathComponent == "bin", FileManager.default.fileExists(atPath: dir.deletingLastPathComponent().appendingPathComponent("pyvenv.cfg").path) { return false }
            guard trustedAncestors(of: dir) else { return false }
        }
        return true
    }

    private static func trustedAncestors(of directory: URL) -> Bool {
        var current = directory
        while current.path != "/" {
            var info = stat()
            if stat(current.path, &info) == 0 {
                guard info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() || info.st_uid == 0 else { return false }
                if info.st_mode & 0o002 != 0 {
                    // Private installation directories in /private/tmp are safe to inspect. The shared directory itself is not.
                    guard current != directory, info.st_uid == 0, info.st_mode & S_ISVTX != 0 else { return false }
                }
            } else if errno != ENOENT { return false }
            current.deleteLastPathComponent()
        }
        return true
    }

    func cliDirectories(system: [URL] = [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]) -> [URL] {
        let common = [".local/bin", ".opencode/bin", ".bun/bin"].map { home.appendingPathComponent($0) }
        let packageDefaults = [".npm-global/bin", "Library/pnpm", ".local/share/pnpm", ".volta/bin", ".cargo/bin", "go/bin"].map { home.appendingPathComponent($0) }
        // Finder-launched GUI apps do not inherit shell initialization for nvm.
        let versions = (try? FileManager.default.contentsOfDirectory(atPath: nodeVersions.path)) ?? []
        let nodes = versions.filter { $0.range(of: #"^v[0-9]+\.[0-9]+\.[0-9]+$"#, options: .regularExpression) != nil }
            .sorted { $0.compare($1, options: .numeric) == .orderedDescending }.prefix(64)
            .map { nodeVersions.appendingPathComponent($0).appendingPathComponent("bin") }
        var seen = Set<String>()
        let shellDirectories = executablePath.map { URL(fileURLWithPath: $0, isDirectory: true) }
        return (common + shellDirectories + system + packageBins + packageDefaults + nodes).filter {
            seen.insert($0.path).inserted && (!forDiscovery || Self.usableDiscoveryDirectory($0.path))
        }
    }

    func executable(_ client: Client) throws -> URL {
        var dirs = cliDirectories()
        if client == .codex {
            dirs.append(contentsOf: [home.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")]
                .map { $0.appendingPathComponent("Codex.app") }
                .filter { Bundle(url: $0)?.bundleIdentifier == "com.openai.codex" }
                .map { $0.appendingPathComponent("Contents/Resources") })
        }
        guard let file = executable(named: client.rawValue, in: dirs) else { throw DefaultClientFailure.missing }
        return file
    }

    func executable(named name: String, in directories: [URL]) -> URL? {
        let wrapperRoot = bin.resolvingSymlinksInPath().standardizedFileURL.path + "/"
        let wrapper = bin.appendingPathComponent(name)
        var wrapperStat = stat()
        let hasWrapper = stat(wrapper.path, &wrapperStat) == 0
        for directory in directories {
            let file = directory.appendingPathComponent(name)
            var info = stat()
            guard stat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, access(file.path, X_OK) == 0 else { continue }
            let resolved = file.resolvingSymlinksInPath().standardizedFileURL
            if forDiscovery {
                // Accept normal npm/uv/Homebrew links while checking the ownership of the executable target.
                guard info.st_uid == getuid() || info.st_uid == 0, info.st_mode & 0o002 == 0,
                      Self.usableDiscoveryDirectory(directory.path), Self.trustedAncestors(of: resolved.deletingLastPathComponent()) else { continue }
            }
            guard !resolved.path.hasPrefix(wrapperRoot),
                  !hasWrapper || info.st_dev != wrapperStat.st_dev || info.st_ino != wrapperStat.st_ino else { continue }
            return file
        }
        return nil
    }
    private func selection(_ client: Client) -> URL { root.appendingPathComponent(client.rawValue + ".selection") }
    func choice(_ client: Client) throws -> Choice {
        guard let data = try contents(selection(client), limit:4096) else { return .init() }
        let parts = String(decoding:data,as:UTF8.self).split(separator:"\n")
        guard parts.count == 3, parts.prefix(2).allSatisfy({ $0 == "-" || UUID(uuidString:String($0)) != nil }) else { throw DefaultClientFailure.changed }
        return .init(current:UUID(uuidString:String(parts[0])),previous:UUID(uuidString:String(parts[1])))
    }
    func select(_ client: Client, id: UUID?, expected: Choice, verify: (() throws -> Void)? = nil) throws {
        try locked {
            try ensureLaunchers()
            let url = selection(client)
            let old = try contents(url)
            guard try choice(client) == expected else { throw DefaultClientFailure.changed }
            if let id { try privateDirectory(profile(id)) }
            try verify?()
            guard id != expected.current else { return }
            let binary = try id == nil ? "-" : executable(client).path
            guard !binary.contains("\n") else { throw DefaultClientFailure.unsafe }
            let data = [id?.uuidString.lowercased() ?? "-", expected.current?.uuidString.lowercased() ?? "-", binary].joined(separator:"\n") + "\n"
            let selected = Data(data.utf8)
            try replace(url, expected:old, with:selected)
            do { try verify?() }
            catch {
                // Restore the entire previous selection, including undo history.
                try replace(url, expected:selected, with:old ?? Data("-\n-\n-\n".utf8))
                throw error
            }
        }
    }
    func automationExecutable(_ client: Client) throws -> URL {
        try locked {
            try ensureLaunchers()
            return bin.appendingPathComponent(client.rawValue)
        }
    }
    private func ensureLaunchers() throws {
        try privateDirectory(bin)
        for client in Client.allCases {
            let file = bin.appendingPathComponent(client.rawValue)
            let expected = Data(launcher(client).utf8)
            if let old = try contents(file) {
                guard old == expected, FileManager.default.isExecutableFile(atPath:file.path) else { throw DefaultClientFailure.changed }
            } else { try replace(file, expected:nil, with:expected, mode:0o700) }
        }
    }

    static func flags(_ client: Client) -> [String] {
        switch client {
        case .codex: return ["-c", "cli_auth_credentials_store=\"file\""]
        case .claude, .opencode: return []
        }
    }
    static func removed(_ client: Client) -> [String] {
        switch client {
        case .codex: return ["OPENAI_API_KEY","CODEX_API_KEY","OPENAI_BASE_URL","CODEX_ACCESS_TOKEN","CODEX_HOME"]
        case .claude: return ["ANTHROPIC_API_KEY","ANTHROPIC_AUTH_TOKEN","CLAUDE_CODE_OAUTH_TOKEN","ANTHROPIC_BASE_URL","ANTHROPIC_CUSTOM_HEADERS",
                              "CLAUDE_CODE_API_KEY_FILE_DESCRIPTOR","CLAUDE_CODE_OAUTH_TOKEN_FILE_DESCRIPTOR","CLAUDE_CONFIG_DIR",
                              "CLAUDE_CODE_USE_BEDROCK","CLAUDE_CODE_USE_VERTEX","CLAUDE_CODE_USE_FOUNDRY"]
        case .opencode: return ["OPENCODE_AUTH_CONTENT","OPENCODE_DB","OPENCODE_SERVER","OPENCODE_API_KEY","XDG_DATA_HOME"]
        }
    }
    static func variable(_ client: Client) -> String {
        switch client { case .codex: return "CODEX_HOME"; case .claude: return "CLAUDE_CONFIG_DIR"; case .opencode: return "XDG_DATA_HOME" }
    }
    func environment(_ client: Client, profile: URL) -> [String:String] {
        var env = ProcessInfo.processInfo.environment.filter { ["HOME","PATH","USER","LOGNAME","TMPDIR","LANG","LC_ALL","SHELL","SSL_CERT_FILE","SSL_CERT_DIR"].contains($0.key) }
        env["HOME"] = home.path
        env[Self.variable(client)] = profile.path
        return env
    }
    private func launcher(_ client: Client) -> String {
        let name = client.rawValue
        let flags = Self.flags(client).map(Self.quote).joined(separator:" ")
        // Shell arguments remain separate. No account name, token or user-supplied command is evaluated.
        return """
        #!/bin/sh
        set -f
        real=''
        old_ifs=$IFS
        IFS=:
        for dir in $PATH; do
            case "$dir" in /*) ;; *) continue ;; esac
            if [ -x "$dir/\(name)" ] && [ ! "$dir/\(name)" -ef "$0" ]; then real="$dir/\(name)"; break; fi
        done
        IFS=$old_ifs
        id=''
        selection=\(Self.quote(selection(client).path))
        if [ -f "$selection" ]; then { IFS= read -r id && IFS= read -r previous && IFS= read -r binary; } < "$selection" || exit 1; fi
        case "$id" in ''|-)
            [ -n "$real" ] || { echo 'Luma: \(name) is missing from PATH.' >&2; exit 127; }
            exec "$real" "$@" ;;
        esac
        case "$id" in *[!0-9a-f-]*) echo 'Luma: invalid profile.' >&2; exit 1 ;; esac
        [ "${#id}" -eq 36 ] || exit 1
        folder=\(Self.quote(profiles.path))/"$id"
        [ -x "$binary" ] && [ ! "$binary" -ef "$0" ] && [ -d "$folder" ] && [ ! -L "$folder" ] || { echo 'Luma: profile unavailable.' >&2; exit 1; }
        unset \(Self.removed(client).joined(separator:" "))
        export \(Self.variable(client))="$folder"
        exec "$binary" \(flags) "$@"

        """
    }
}
