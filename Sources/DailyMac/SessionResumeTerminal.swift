import AppKit
import Darwin

enum SessionTerminalChoice: String, CaseIterable {
    case terminal = "Terminal", iTerm = "iTerm2", ghostty = "Ghostty", warp = "Warp"
    case wezterm = "WezTerm", kaku = "Kaku", kitty = "kitty", alacritty = "Alacritty"

    var bundleID: String {
        switch self {
        case .terminal: return "com.apple.Terminal"
        case .iTerm: return "com.googlecode.iterm2"
        case .ghostty: return "com.mitchellh.ghostty"
        case .warp: return "dev.warp.Warp-Stable"
        case .wezterm: return "com.github.wez.wezterm"
        case .kaku: return "fun.tw93.kaku"
        case .kitty: return "net.kovidgoyal.kitty"
        case .alacritty: return "org.alacritty"
        }
    }

    @MainActor static var installed: [Self] {
        allCases.filter { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0.bundleID) != nil }
    }

    // The document-based terminals receive Finder's Open event, including in an existing instance.
    func applicationArguments(script: URL) -> [String]? {
        let run = ["/bin/sh", script.path]
        switch self {
        case .terminal, .iTerm, .ghostty, .warp: return nil
        case .wezterm, .kaku: return ["start", "--"] + run
        case .kitty: return ["-o", "macos_quit_when_last_window_closed=yes"] + run
        case .alacritty: return ["-e"] + run
        }
    }

    @MainActor func launch(_ makeScript: @escaping @Sendable () throws -> URL) async throws {
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            throw CocoaError(.fileNoSuchFile)
        }
        let script = try await Task.detached(priority: .userInitiated, operation: makeScript).value
        do {
            let configuration = NSWorkspace.OpenConfiguration()
            if let arguments = applicationArguments(script: script) {
                configuration.arguments = arguments
                configuration.createsNewApplicationInstance = true
                _ = try await NSWorkspace.shared.openApplication(at: app, configuration: configuration)
            } else {
                _ = try await NSWorkspace.shared.open([script], withApplicationAt: app, configuration: configuration)
            }
        } catch {
            try? FileManager.default.removeItem(at: script)
            throw error
        }
    }
}

enum SessionResumeScript {
    static func create(target: SessionTarget, directory: URL?,
                       temporary: URL = FileManager.default.temporaryDirectory,
                       home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       environment: [String: String] = ProcessInfo.processInfo.environment,
                       historyFolder: URL? = nil, isolated: Bool = false) throws -> URL {
        let quote = SessionTerminal.shellQuoted
        let cwd: String?, client: DefaultClientSwitch.Client, args: [String], folder: URL
        switch target {
        case .local(let row):
            cwd = directory?.path
            client = row.source == .codex ? .codex : .claude
            args = [row.source == .codex ? "resume" : "--resume", row.uuid.uuidString.lowercased()]
            folder = historyFolder ?? home.appendingPathComponent(row.source == .codex ? ".codex" : ".claude")
        case .openCode(let row):
            guard OpenCodeSessions.validID(row.id) else { throw CocoaError(.fileReadCorruptFile) }
            cwd = row.directory.isEmpty ? nil : row.directory
            client = .opencode
            args = ["--session", row.id]
            let db = OpenCodeDatabase.url(home: home, environment: environment)
            folder = historyFolder ?? db.deletingLastPathComponent().deletingLastPathComponent()
        }
        let variable = DefaultClientSwitch.variable(client)
        var historyEnvironment = isolated ? "unset " + DefaultClientSwitch.removed(client).joined(separator: " ") + "\n" : ""
        if client == .opencode { historyEnvironment += "unset OPENCODE_DB\n" }
        if client == .claude && folder.standardizedFileURL == home.appendingPathComponent(".claude").standardizedFileURL {
            historyEnvironment += "unset CLAUDE_CONFIG_DIR"
        } else {
            historyEnvironment += "export " + variable + "=" + quote(folder.path)
        }
        let flags = isolated ? DefaultClientSwitch.flags(client) : []
        var command = ([client.rawValue] + flags + args).map(quote).joined(separator: " ")
        if client == .opencode, historyPOSIXPath(folder.standardizedFileURL.path).hasPrefix(historyPOSIXPath(LocalOpenCodeProfile.root(home).path) + "/") {
            guard folder.lastPathComponent == "data" else { throw DefaultClientFailure.unsafe }
            let profile = try LocalOpenCodeProfile.load(folder: folder.deletingLastPathComponent(), home: home)
            let binary = try DefaultClientSwitch(home: home).executable(.opencode)
            command = try profile.restoredLaunch(binary: binary, home: home).invocation(extraArguments: args)
            historyEnvironment = ""
        }
        if let cwd {
            guard cwd.hasPrefix("/"), cwd.rangeOfCharacter(from: .controlCharacters) == nil else {
                throw CocoaError(.fileReadInvalidFileName)
            }
        }
        let fm = FileManager.default
        let root = temporary.appendingPathComponent("luma-session-resume-" + String(getuid()), isDirectory: true)
        if mkdir(root.path, 0o700) != 0, errno != EEXIST { throw CocoaError(.fileWriteNoPermission) }
        var info = stat()
        guard lstat(root.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == getuid(), info.st_mode & 0o077 == 0 else { throw CocoaError(.fileWriteNoPermission) }

        // An Open request can be accepted even if the user later dismisses the terminal's prompt.
        for file in try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            where file.pathExtension == "command" && UUID(uuidString: file.deletingPathExtension().lastPathComponent) != nil {
            if lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
               info.st_mtimespec.tv_sec < time(nil) - 86400 { _ = unlink(file.path) }
        }
        let file = root.appendingPathComponent(UUID().uuidString + ".command")
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o700)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        // These rows belong to the original history store. Skip Luma's separate default-account
        // launcher for this invocation so a selected isolated profile cannot hide the requested ID.
        let managedBin = home.appendingPathComponent("Library/Application Support/Luma/ClientDefaults/bin")
        let payload = """
        typeset -a session_path
        for item in "${path[@]}"; do
            [[ "$item" -ef \(quote(managedBin.path)) ]] || session_path+=("$item")
        done
        path=("${session_path[@]}" "$HOME/.local/bin" "$HOME/.opencode/bin" /opt/homebrew/bin /usr/local/bin)
        \(historyEnvironment)
        \(cwd.map { "builtin cd -- " + quote($0) + " || exit 1\n" } ?? "")exec \(command)
        """
        let script = "#!/bin/sh\n/bin/rm -f -- " + quote(file.path) + "\nexec /bin/zsh -ilc " + quote(payload) + "\n"
        do {
            try handle.write(contentsOf: Data(script.utf8))
            try handle.close()
            return file
        } catch {
            _ = unlink(file.path)
            throw error
        }
    }
}
