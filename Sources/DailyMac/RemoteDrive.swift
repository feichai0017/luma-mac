import Combine
import Foundation

struct RemoteDriveInstallation {
    let executable: URL?
    let config: URL?

    static func detect() -> Self {
        let fm = FileManager.default
        let executable = ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone", "/opt/local/bin/rclone"]
            .map { URL(fileURLWithPath: $0) }.first { fm.isExecutableFile(atPath: $0.path) }
        let home = fm.homeDirectoryForCurrentUser
        var paths: [URL] = []
        if let configured = ProcessInfo.processInfo.environment["RCLONE_CONFIG"], configured.hasPrefix("/") {
            paths = [URL(fileURLWithPath: configured)]
        } else {
            if let executable { paths.append(executable.resolvingSymlinksInPath().deletingLastPathComponent().appendingPathComponent("rclone.conf")) }
            if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], xdg.hasPrefix("/") {
                paths.append(URL(fileURLWithPath: xdg).appendingPathComponent("rclone/rclone.conf"))
            }
            paths += [home.appendingPathComponent(".config/rclone/rclone.conf"), home.appendingPathComponent(".rclone.conf")]
        }
        let config = paths.first {
            (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && fm.isReadableFile(atPath: $0.path)
        }
        return Self(executable: executable, config: config)
    }
}

struct RemoteAccount: Decodable, Identifiable, Equatable {
    let name, type: String
    var id: String { name }
    var provider: String? { ["drive": "Google Drive", "onedrive": "OneDrive", "dropbox": "Dropbox"][type] }
    var allowed: Bool {
        let forbidden = CharacterSet(charactersIn: ":/,\\").union(.controlCharacters)
        return provider != nil && !name.isEmpty && !name.hasPrefix("-") && name.rangeOfCharacter(from: forbidden) == nil
    }
}

struct RemoteEntry: Decodable {
    let name: String
    let size: Int64
    let folder: Bool
    enum CodingKeys: String, CodingKey { case name = "Name", size = "Size", folder = "IsDir" }
    var validComponent: Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

@MainActor
final class RemoteDrive: ObservableObject {
    @Published private(set) var installation: RemoteDriveInstallation
    @Published private(set) var accounts: [RemoteAccount] = []
    @Published private(set) var account: RemoteAccount?
    @Published private(set) var components: [String] = []
    @Published private(set) var entries: [RemoteEntry] = []
    @Published private(set) var partial = false
    @Published private(set) var largeOnly = false
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    @Published private(set) var duplicateReport: RemoteDuplicateReport?
    @Published var comparisonFolder: RemoteComparisonFolder?
    var currentComparison: RemoteComparisonFolder? {
        guard let account, let report = duplicateReport else { return nil }
        return RemoteComparisonFolder(account:account,components:components,report:report)
    }
    private let runner = ToolProcess()
    private var timeout: Task<Void, Never>?
    private var timedOut = false

    init(installation: RemoteDriveInstallation = .detect()) { self.installation = installation }

    func refreshTools() { if !busy { installation = .detect() } }

    func connect() {
        guard !busy else { return }
        duplicateReport = nil
        comparisonFolder = nil
        accounts = []; account = nil; components = []; entries = []; partial = false; largeOnly = false
        execute(["listremotes", "--json"]) { [weak self] result in
            guard let self else { return }
            guard !result.truncated,
                  let all = try? JSONDecoder().decode([RemoteAccount].self, from: Data(result.output.utf8)) else {
                self.message = "账号列表无法解析。请确认当前 rclone 支持 listremotes --json。"; return
            }
            var seen = Set<String>()
            self.accounts = all.filter { $0.allowed && seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
            if self.accounts.isEmpty { self.message = "配置中没有支持的 Google Drive、OneDrive 或 Dropbox 账号。" }
        }
    }

    func open(_ remote: RemoteAccount) {
        guard !busy && accounts.contains(remote) else { return }
        list(remote, components: [], large: false)
    }

    func enter(_ entry: RemoteEntry) {
        guard !busy, let account, entry.folder && entry.validComponent,
              uniqueDirectory(entry) else { return }
        list(account, components: components + [entry.name], large: false)
    }

    func uniqueDirectory(_ entry: RemoteEntry) -> Bool {
        entries.filter { $0.name == entry.name }.count == 1
    }

    func up() {
        guard !busy, let account, !components.isEmpty else { return }
        list(account, components: Array(components.dropLast()), large: false)
    }

    func filterLarge(_ large: Bool) {
        guard !busy, let account else { return }
        list(account, components: components, large: large)
    }

    func scanDuplicates() {
        guard !busy, let account, account.allowed, accounts.contains(account) else { return }
        duplicateReport = nil
        var args = ["lsjson", "--recursive", "--max-depth", "8", "--files-only", "--hash", "--no-mimetype",
                    "--no-modtime", "--contimeout", "8s", "--timeout", "15s", "--retries", "1", "--low-level-retries", "1"]
        if account.type == "drive" { args.append("--drive-skip-shortcuts") }
        args += ["--", account.name + ":" + components.joined(separator: "/")]
        execute(args) { [weak self] result in
            do { self?.duplicateReport = try RemoteDuplicateReport.parse(result.output, truncated: result.truncated, account: account) }
            catch { self?.message = "无法识别服务端返回的文件摘要。" }
        }
    }

    private func list(_ remote: RemoteAccount, components path: [String], large: Bool) {
        duplicateReport = nil
        var args = ["lsjson", "--max-depth", "1", "--no-mimetype", "--no-modtime", "--contimeout", "8s",
                    "--timeout", "15s", "--retries", "1", "--low-level-retries", "1"]
        if large { args += ["--files-only", "--min-size", "100M"] }
        args += ["--", remote.name + ":" + path.joined(separator: "/")]
        execute(args) { [weak self] result in
            guard let self else { return }
            let decoder = JSONDecoder()
            let records: [RemoteEntry]
            if result.truncated {
                // rclone writes one complete JSON object per line; the last
                // line can be truncated inside a multi-byte filename.
                records = result.output.split(separator: "\n", omittingEmptySubsequences: false).dropLast().compactMap { line in
                    var item = line.trimmingCharacters(in: .whitespacesAndNewlines)
                    if item.hasSuffix(",") { item.removeLast() }
                    return try? decoder.decode(RemoteEntry.self, from: Data(item.utf8))
                }
            } else {
                guard let decoded = try? decoder.decode([RemoteEntry].self, from: Data(result.output.utf8)) else {
                    self.message = "rclone 返回了无法识别的目录格式。"; return
                }
                records = decoded
            }
            self.entries = Array(records.prefix(2000)).sorted {
                if $0.folder != $1.folder { return $0.folder }
                if !$0.folder && $0.size != $1.size { return $0.size > $1.size }
                return $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
            self.partial = result.truncated || records.count > 2000
            self.account = remote
            self.components = path
            self.largeOnly = large
            if self.entries.isEmpty { self.message = self.partial ? "达到读取上限，当前样本没有完整条目。" : "当前条件下没有条目。" }
        }
    }

    private func execute(_ operation: [String], success: @escaping @MainActor (ToolProcess.Result) -> Void) {
        guard !busy, let exe = installation.executable, let config = installation.config else { return }
        // Only the rclone subprocess consumes the config; never dump it. Use
        // the global config flags before any command-local "--" separator.
        let args = ["--config", config.path, "--ask-password=false", "--log-level", "ERROR"] + operation
        timedOut = false
        message = nil
        do {
            try runner.run(executable: exe, arguments: args, prefixLimit: 1_048_576, discardErrors: true, completion: { [weak self] result in
                guard let self else { return }
                self.timeout?.cancel(); self.timeout = nil; self.busy = false
                if result.cancelled {
                    self.message = self.timedOut ? "服务未在 45 秒内完成响应。" : "已取消读取。"
                } else if result.code != 0 && !result.truncated {
                    self.message = "rclone 读取失败（退出码 \(result.code)）。请检查账号授权、网络和配置是否需要交互解锁。"
                } else { success(result) }
            })
            busy = true
            timeout = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: 45_000_000_000) } catch { return }
                self?.timedOut = true
                self?.runner.cancel()
            }
        } catch { message = "未能启动本地 rclone。" }
    }

    func cancel() { if busy { runner.cancel() } }
}
