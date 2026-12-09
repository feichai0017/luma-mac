import Foundation

/// Only our exact status line can be detached. Other custom scripts belong to the user.
struct AntigravityStatusLine {
    enum State { case available, installed, conflict }
    private static let relative = ".gemini/antigravity-cli/settings.json"
    private let home: URL
    private let executable: String

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser, executable: String? = MCPAutoSetup.installedLuma()) throws {
        guard let executable, executable.hasPrefix("/"),
              !executable.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw CatalogFailure("请从已安装的栖光接入状态行。")
        }
        self.home = home.resolvingSymlinksInPath().standardizedFileURL
        self.executable = executable
    }

    private var entry: [String: String] {
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return ["type": "command", "command": quoted + " agent antigravity-status"]
    }

    private func read(remove: Bool) throws -> (State, AgentToolCatalog.Change?) {
        let original = try AgentToolCatalog.configSnapshot(root: home, relativePath: Self.relative)
        let document = try MCPAutoSetupJSON(original ?? Data("{}".utf8), jsonc: false)
        let change = try document.edit(path: ["statusLine"], entry: entry, remove: remove)
        if change.conflict { return (.conflict, nil) }
        let current: State = change.managed ? .installed : .available
        guard let replacement = change.replacement else { return (current, nil) }
        return (current, .init(root: home, path: Self.relative, original: original, replacement: replacement,
                               source: nil, review: Self.relative, remove: remove, skillContents: nil))
    }

    func state() throws -> State { try read(remove: false).0 }

    func setEnabled(_ enabled: Bool) throws {
        let (current, change) = try read(remove: !enabled)
        guard current != .conflict else { throw CatalogFailure("agy 已有自定义状态行，请先在客户端核对。") }
        if let change {
            try AgentToolCatalog.apply(change)
            if !enabled { try AntigravityStatusEvidence.disconnect(home: home) }
        }
        guard try state() == (enabled ? .installed : .available) else {
            throw CatalogFailure("设置已被其他程序更改，请重新检查。")
        }
    }

    static let didObserve = Notification.Name("org.lumaworkbench.agyStatusEvent")

    func receive(_ input: Data) throws -> String {
        let account = try AntigravityStatusEvidence.capture(input, home: home) {
            try state() == .installed
        }
        var labels = ["栖光", account?.title ?? "等待账号"]
        if let object = try? JSONSerialization.jsonObject(with: input) as? [String: Any] {
            if let model = object["model"] as? [String: Any], let name = model["display_name"] as? String,
               !name.isEmpty, name.utf8.count <= 80, !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                labels.append(name)
            }
            if let window = object["context_window"] as? [String: Any],
               let n = window["used_percentage"] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
               (0...100).contains(n.doubleValue) { labels.append("上下文 \(n.intValue)%") }
        }
        return labels.joined(separator: " · ")
    }

    static func run(_ arguments: [String]) -> Int32 {
        do {
            let hook = try Self()
            switch arguments {
            case ["enable"], ["disable"]:
                try hook.setEnabled(arguments[0] == "enable")
                print(arguments[0] == "enable" ? "Antigravity 状态行已接入" : "Antigravity 状态行已断开")
            case ["check"]:
                print(try hook.state())
            case []:
                var input = Data()
                while let chunk = try FileHandle.standardInput.read(upToCount: 8192), !chunk.isEmpty {
                    guard input.count + chunk.count <= 512 * 1024 else { throw CatalogFailure("事件过大") }
                    input.append(chunk)
                }
                let output = try hook.receive(input)
                print(output)
                DistributedNotificationCenter.default().post(name: didObserve, object: nil)
            default: return 2
            }
            return 0
        } catch {
            if arguments.isEmpty {
                print("栖光 · 暂无账号观测")
                return 0
            }
            FileHandle.standardError.write(Data("无法更改或核对状态行，请在栖光内检查设置。\n".utf8))
            return 1
        }
    }
}
