import Darwin
import Foundation

enum AgentDiscoveryClient: String, CaseIterable, Codable, Identifiable {
    case codex, claude, opencode, gemini, harness, antigravity, aider, qwen, crush, goose
    case cursor, copilot, kiro, windsurf, kimi, minimax, warp, droid

    var id: Self { self }
    var accountProvider: AccountProvider? {
        switch self {
        case .codex: return .codex
        case .claude: return .claude
        case .opencode: return .opencode
        default: return nil
        }
    }

    var canObserveLogin: Bool { accountProvider != nil || self == .harness || self == .antigravity }

    private static let catalog = Dictionary(uniqueKeysWithValues: AgentProductRule.all.map { ($0.id, $0) })
    var title: String {
        switch self {
        case .claude: return "Claude Code"
        case .qwen: return "Qwen Code"
        case .crush: return "Crush"
        case .goose: return "Goose"
        default: return Self.catalog[rawValue]?.name ?? rawValue
        }
    }
    fileprivate var commands: [String] {
        if self == .antigravity { return ["agy", "antigravity"] }
        return [Self.catalog[rawValue]?.binary ?? rawValue]
    }
    fileprivate var bundleID: String? {
        switch self {
        case .codex: return "com.openai.codex"
        case .claude: return "com.anthropic.claudefordesktop"
        case .opencode: return "ai.opencode.desktop"
        case .harness: return "com.deepseek.dsh"
        case .antigravity: return "com.google.antigravity"
        case .goose: return "com.electron.goose"
        case .cursor: return "com.todesktop.230313mzl4w4u92"
        case .kiro: return "dev.kiro.desktop"
        case .windsurf: return "com.exafunction.windsurf"
        case .warp: return "dev.warp.Warp-Stable"
        default: return nil
        }
    }
    fileprivate var appName: String? { self == .goose ? "Goose.app" : Self.catalog[rawValue]?.app }
}

struct AgentDiscoveryInventory {
    let home: URL
    private let environment: [String: String]
    private let systemBins: [URL]
    private let apps: [URL]
    private let defaults: DefaultClientSwitch

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         environment: [String: String] = ProcessInfo.processInfo.environment,
         systemBins: [URL] = [URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")],
         applicationDirectories: [URL]? = nil) {
        let defaults = DefaultClientSwitch(home: home, environment: environment, forDiscovery: true)
        self.home = defaults.home
        self.environment = environment
        self.defaults = defaults
        self.systemBins = systemBins
        self.apps = applicationDirectories ?? [defaults.home.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")]
    }

    private func installation(_ client: AgentDiscoveryClient, bins: [URL]) -> URL? {
        var candidates = bins
        if client == .codex {
            candidates += apps.map { $0.appendingPathComponent("Codex.app") }
                .filter { Bundle(url: $0)?.bundleIdentifier == client.bundleID }
                .map { $0.appendingPathComponent("Contents/Resources") }
        }
        for command in client.commands {
            if client == .goose {
                // Several unrelated Homebrew formulas install an executable named goose.
                for bin in candidates {
                    let candidate = bin.appendingPathComponent(command)
                    let path = candidate.resolvingSymlinksInPath().path
                    guard path.contains("/Cellar/block-goose-cli/") || path.contains("/node_modules/@aaif/goose-") else { continue }
                    if let exe = defaults.executable(named: command, in: [bin]) { return exe }
                }
            } else if let exe = defaults.executable(named: command, in: candidates) { return exe }
        }
        guard let name = client.appName, let expected = client.bundleID else { return nil }
        for dir in apps {
            let app = dir.appendingPathComponent(name)
            guard let bundle = Bundle(url: app), bundle.bundleIdentifier?.lowercased() == expected.lowercased(),
                  let exe = bundle.executableURL, let info = DiscoveryStamp(exe.path), info.kind == S_IFREG,
                  access(exe.path, X_OK) == 0 else { continue }
            return exe
        }
        return nil
    }

    func installed(only clients: Set<AgentDiscoveryClient> = Set(AgentDiscoveryClient.allCases)) -> Set<AgentDiscoveryClient> {
        let bins = defaults.cliDirectories(system: systemBins)
        return Set(clients.filter { installation($0, bins: bins) != nil })
    }

    private func directory(_ key: String, fallback: String) -> URL {
        if let value = environment[key], value.hasPrefix("/"), value.utf8.count < 4096,
           value.rangeOfCharacter(from: .controlCharacters) == nil { return URL(fileURLWithPath: value, isDirectory: true) }
        return home.appendingPathComponent(fallback)
    }

    private func identitySignals(_ client: AgentDiscoveryClient) -> [URL] {
        if client == .antigravity {
            return [home.appendingPathComponent(".gemini/antigravity-cli/settings.json"),
                    home.appendingPathComponent("Library/Application Support/Luma/UsageOwnership/antigravity-status-v1.json")]
        }
        if client == .harness {
            return [directory("DSH_HOME", fallback: ".dsh").appendingPathComponent("profiles/desktop/cordis.patch.yml"),
                    home.appendingPathComponent("Library/Application Support/Luma/HarnessLaunch/desktop-account-observer-v1"),
                    directory("DSH_HOME", fallback: ".dsh").appendingPathComponent("storages/luma-usage/v1/current-desktop.json")]
        }
        guard let kind = DefaultClientSwitch.Client(rawValue: client.rawValue) else { return [] }
        var result = [defaults.root.appendingPathComponent(kind.rawValue + ".selection")]
        // Only read Luma's own selection receipt. Provider files are observed using stat and O_EVTONLY.
        let profile = (try? defaults.choice(kind))?.current.map(defaults.profile)
        switch kind {
        case .codex:
            result.append((profile ?? directory("CODEX_HOME", fallback: ".codex")).appendingPathComponent("auth.json"))
        case .claude:
            result.append((profile ?? directory("CLAUDE_CONFIG_DIR", fallback: ".claude")).appendingPathComponent(".credentials.json"))
        case .opencode:
            result.append((profile ?? directory("XDG_DATA_HOME", fallback: ".local/share")).appendingPathComponent("opencode/auth.json"))
        }
        return result
    }

    fileprivate struct Sample {
        var marks = [AgentDiscoveryClient: [String: DiscoveryStamp]]()
        var directories = Set<String>()
        var files = Set<String>()
    }

    fileprivate func sample(selected: Set<AgentDiscoveryClient>, clients: Set<AgentDiscoveryClient>) -> Sample {
        let bins = defaults.cliDirectories(system: systemBins)
        var sample = Sample()
        for dir in bins + apps + [defaults.nodeVersions] { sample.directories.insert(dir.path) }
        for client in clients {
            var marks = [String: DiscoveryStamp]()
            // A standalone dsh CLI can predate the desktop bundle that supplies the hook.
            if client == .harness, selected.contains(client), let name = client.appName {
                for root in apps {
                    let plist = root.appendingPathComponent(name + "/Contents/Info.plist")
                    if let stamp = DiscoveryStamp(plist.path) { marks[plist.path] = stamp }
                    sample.files.insert(plist.path)
                    sample.directories.insert(plist.deletingLastPathComponent().path)
                }
            }
            if let exe = installation(client, bins: bins), let stamp = DiscoveryStamp(exe.path) {
                marks[exe.path] = stamp
            }
            if selected.contains(client), client.canObserveLogin {
                for file in identitySignals(client) {
                    if let stamp = DiscoveryStamp(file.path, follow: false) { marks[file.path] = stamp }
                    sample.files.insert(file.path)
                    sample.directories.insert(file.deletingLastPathComponent().path)
                }
            }
            sample.marks[client] = marks
        }
        return sample
    }

    @MainActor func watch(selected: Set<AgentDiscoveryClient>, discoverNew: Bool,
                          onChange: @escaping @MainActor (Set<AgentDiscoveryClient>) -> Void) -> AgentDiscoveryWatcher? {
        let clients = discoverNew ? Set(AgentDiscoveryClient.allCases) : selected
        guard !clients.isEmpty else { return nil }
        return AgentDiscoveryWatcher(inventory: self, selected: selected, clients: clients, changed: onChange)
    }
}

struct DiscoveryStamp: Equatable {
    let device: dev_t
    let inode: ino_t
    let kind: mode_t
    let mode: mode_t
    let size: off_t
    let seconds: Int
    let nanos: Int
    let changedSeconds: Int
    let changedNanos: Int

    init?(_ path: String, follow: Bool = true) {
        var info = stat()
        guard (follow ? stat(path, &info) : lstat(path, &info)) == 0 else { return nil }
        device = info.st_dev
        inode = info.st_ino
        kind = info.st_mode & S_IFMT
        mode = info.st_mode
        size = info.st_size
        seconds = info.st_mtimespec.tv_sec
        nanos = info.st_mtimespec.tv_nsec
        changedSeconds = info.st_ctimespec.tv_sec
        changedNanos = info.st_ctimespec.tv_nsec
    }
}

/// Shallow vnode notifications do not deliver names or activity below sibling directories.
/// For a missing bin directory, watch its existing parent and descend when the installer creates it.
/// Subscription state belongs to the serial queue; delivery and its cancellation gate belong to MainActor.
final class AgentDiscoveryWatcher: @unchecked Sendable {
    private struct Handle {
        let device: dev_t
        let inode: ino_t
        let source: DispatchSourceFileSystemObject
    }
    private let queue = DispatchQueue(label: "org.lumaworkbench.discovery.files", qos: .utility)
    private let inventory: AgentDiscoveryInventory
    private let selected: Set<AgentDiscoveryClient>
    private let clients: Set<AgentDiscoveryClient>
    private let changed: @MainActor (Set<AgentDiscoveryClient>) -> Void
    private var handles = [String: Handle]()
    private var previous: [AgentDiscoveryClient: [String: DiscoveryStamp]]?
    private var scheduled = false
    private var stopped = false
    @MainActor private var delivers = true

    @MainActor fileprivate init(inventory: AgentDiscoveryInventory, selected: Set<AgentDiscoveryClient>,
                                clients: Set<AgentDiscoveryClient>, changed: @escaping @MainActor (Set<AgentDiscoveryClient>) -> Void) {
        self.inventory = inventory
        self.selected = selected
        self.clients = clients
        self.changed = changed
        queue.async { [weak self] in self?.refresh() }
    }

    private func refresh() {
        guard !stopped else { return }
        scheduled = false
        let sample = inventory.sample(selected: selected, clients: clients)
        var needed = [String: DiscoveryStamp]()
        for directory in sample.directories {
            var url = URL(fileURLWithPath: directory).resolvingSymlinksInPath().standardizedFileURL
            while url.path != "/" {
                if let stamp = DiscoveryStamp(url.path), stamp.kind == S_IFDIR {
                    needed[url.path] = stamp
                    break
                }
                url.deleteLastPathComponent()
            }
        }
        for file in sample.files {
            if let stamp = DiscoveryStamp(file, follow: false), stamp.kind == S_IFREG { needed[file] = stamp }
        }
        for (path, handle) in handles where handle.inode != needed[path]?.inode || handle.device != needed[path]?.device {
            handles.removeValue(forKey: path)?.source.cancel()
        }
        for (path, expected) in needed where handles[path] == nil {
            let fd = open(path, O_EVTONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard fd >= 0 else { continue }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == expected.device, info.st_ino == expected.inode else { close(fd); continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write,.extend,.attrib,.rename,.delete,.revoke,.link], queue: queue)
            source.setEventHandler { [weak self] in self?.schedule() }
            source.setCancelHandler { close(fd) }
            handles[path] = Handle(device: expected.device, inode: expected.inode, source: source)
            source.resume()
        }
        if let previous {
            let changes = Set(clients.filter { previous[$0] != sample.marks[$0] })
            if !changes.isEmpty {
                Task { @MainActor [weak self] in
                    guard let self, delivers else { return }
                    changed(changes)
                }
            }
        } else {
            // Close the gap between the first snapshot and arming the vnode subscriptions.
            schedule()
        }
        previous = sample.marks
    }
    private func schedule() {
        guard !scheduled, !stopped else { return }
        scheduled = true
        queue.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self] in self?.refresh() }
    }

    @MainActor func stop() {
        delivers = false
        queue.async { [self] in
            stopped = true
            for handle in handles.values { handle.source.cancel() }
            handles.removeAll()
        }
    }
    deinit { for handle in handles.values { handle.source.cancel() } }
}
