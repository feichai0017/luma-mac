import AppKit
import SwiftUI

struct AgentSetupView: View {
    var showsTitle = true

    private enum TaskKind: String, CaseIterable {
        case discovery = "后台发现", accounts = "账号", tools = "MCP 工具", local = "本地模型", harness = "DeepSeek Harness"
        var icon: String {
            switch self {
            case .discovery: return "antenna.radiowaves.left.and.right"
            case .accounts: return "person.crop.circle"
            case .tools: return "wrench.and.screwdriver"
            case .local: return "cpu"
            case .harness: return "point.3.connected.trianglepath.dotted"
            }
        }
        var identifier: String {
            switch self { case .discovery: return "discovery"; case .accounts: return "accounts"; case .tools: return "mcp"; case .local: return "models"; case .harness: return "harness" }
        }
    }

    @State private var selected: TaskKind = .discovery
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if showsTitle {
                Label("Agent 自动接入", systemImage: "slider.horizontal.3")
                    .font(.system(size: 24, weight: .semibold, design: .rounded))
            }
            HStack(spacing: 8) {
                ForEach(TaskKind.allCases, id: \.self) { task in
                    Button {
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) { selected = task }
                    } label: {
                        Label(task.rawValue, systemImage: task.icon).font(.callout.weight(.medium))
                            .lineLimit(1).minimumScaleFactor(0.78)
                            .frame(maxWidth: .infinity).padding(.vertical, 9)
                            .background(selected == task ? LumaTheme.mint.opacity(0.16) : Color.white.opacity(0.04),
                                        in: RoundedRectangle(cornerRadius: 10))
                            .contentShape(Rectangle())
                    }.buttonStyle(LumaGlassPressStyle()).foregroundStyle(selected == task ? LumaTheme.mint : LumaTheme.secondary)
                        .accessibilityAddTraits(selected == task ? .isSelected : [])
                        .accessibilityIdentifier("setup.tab." + task.identifier)
                }
            }
            Group {
                switch selected {
                case .discovery: AgentDiscoveryView()
                case .accounts:
                    VStack(alignment: .leading, spacing: 14) {
                        AccountAutoSetupView()
                        GoogleAgentSignIn()
                    }
                case .tools: MCPAutoSetupView()
                case .local:
                    VStack(alignment: .leading, spacing: 12) {
                        LocalModelAutoSetupView()
                        OpenAgentInstallView()
                    }
                case .harness: HarnessSetupView()
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(17)
            .lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
            .onReceive(NotificationCenter.default.publisher(for: .lumaOpenTool)) { notice in
                if notice.object as? String == "agent-setup" { selected = .discovery }
            }
    }
}

struct HarnessSetupView: View {
    @State private var setup = HarnessAutoSetup()
    @State private var observing = HarnessAutoSetup().accountObservationEnabled
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("在 Harness 中使用栖光", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
            if let cli = setup.cli {
                Text("使用已安装的 Harness 启动本机 Web 界面，并自动加载栖光的只读 MCP 工具。账号、模型和授权继续由 Harness 管理。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                Toggle("在本次和以后的栖光启动中识别 DeepSeek 账号", isOn: Binding(
                    get: { observing },
                    set: { enabled in
                        do {
                            try setup.setAccountObservationEnabled(enabled)
                            observing = enabled
                            message = enabled ? "下次从栖光启动 Harness 时生效。" : "已停止采集新的账号归属。"
                        } catch { message = "未能更新本机账号识别设置。" }
                    }
                )).toggleStyle(.switch).disabled(busy).accessibilityIdentifier("setup.harness.observe")
                Text("在本机保存脱敏账号和用量事件的关联。仅适用于下方启动的 Web 工作区，可随时关闭。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                HStack {
                    Button("配置并启动 Harness", systemImage: "play.fill") { launch() }
                        .buttonStyle(LumaButton(primary: true)).disabled(busy)
                        .accessibilityIdentifier("setup.harness.launch")
                    if let app = setup.desktop {
                        Button("打开桌面客户端") { NSWorkspace.shared.open(app) }.buttonStyle(LumaButton())
                    }
                }
                Text(cli.path).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(LumaTheme.secondary)
            } else {
                Text("未找到 DeepSeek Harness。安装桌面版并回到这里，即可使用内置的 dsh。")
                    .foregroundStyle(LumaTheme.secondary)
                HStack {
                    Link("获取 DeepSeek Harness", destination: URL(string: "https://deepseek.com/harness/")!)
                    Button("重新检测") { setup = HarnessAutoSetup() }.buttonStyle(LumaButton())
                }
            }
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("setup.harness.panel")
    }

    private func launch() {
        guard let path = MCPAutoSetup.installedLuma() else { message = "请从应用程序文件夹或 Homebrew Cask 安装的位置打开栖光。"; return }
        let exe = URL(fileURLWithPath: path)
        busy = true; message = ""
        let setup = self.setup
        let observeAccount = observing
        Task {
            defer { busy = false }
            do {
                let plan = try await Task.detached(priority: .userInitiated) { try setup.prepare(luma: exe, observeAccount: observeAccount) }.value
                let command = ([plan.cli.path] + plan.arguments).map(SessionTerminal.shellQuoted).joined(separator: " ")
                let opened = await SessionTerminal.launch(command: command)
                message = opened ? "已交给终端启动。Harness 会打开本机网页；首次使用可在那里登录。按终端中的 Ctrl-C 结束本次服务。" : "终端未能打开。请检查栖光的终端自动化权限。"
            } catch { message = "无法准备 Harness 启动配置。" + error.localizedDescription }
        }
    }
}


/// These clients own the interactive Google sign-in flow. Starting the app
/// does not prove identity or grant Luma access to subscription metrics.
private struct GoogleAgentSignIn: View {
    private struct Client: Identifiable {
        let name: String
        let target: URL
        let isApp: Bool
        var id: String { name }
    }

    @State private var installed: [Client] = []
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !installed.isEmpty {
                Divider()
                Text("在客户端中登录").font(.subheadline.weight(.semibold))
                ForEach(installed) { client in
                    HStack {
                        Text(client.name)
                        Spacer()
                        Button("打开 " + client.name) {
                            Task {
                                if client.isApp {
                                    do {
                                        _ = try await NSWorkspace.shared.openApplication(at: client.target, configuration: .init())
                                        message = "已打开 " + client.name + "。"
                                    } catch { message = "客户端未能打开。" }
                                } else {
                                    let command = "/bin/sh -c " + SessionTerminal.shellQuoted("cd " +
                                        SessionTerminal.shellQuoted(FileManager.default.homeDirectoryForCurrentUser.path) +
                                        " && exec " + SessionTerminal.shellQuoted(client.target.path))
                                    message = await SessionTerminal.launch(command: command)
                                        ? "已交给官方 CLI 打开。首次登录可在其中选择 Google 账号授权。" : "终端未能打开。"
                                }
                            }
                        }.buttonStyle(LumaButton())
                    }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(LumaTheme.secondary) }
            }
        }
        .onAppear {
            let home = FileManager.default.homeDirectoryForCurrentUser
            let directories = [home.appendingPathComponent(".local/bin"), URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]
            func binary(_ name: String) -> URL? {
                directories.map { $0.appendingPathComponent(name) }.first {
                    FileManager.default.isExecutableFile(atPath: $0.path) &&
                    (try? $0.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                }
            }
            var result: [Client] = []
            if let cli = binary("gemini") { result.append(Client(name: "Gemini CLI", target: cli, isApp: false)) }
            let apps = [home.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")]
            if let app = apps.map({ $0.appendingPathComponent("Antigravity.app") }).first(where: { Bundle(url: $0)?.executableURL != nil }) {
                result.append(Client(name: "Antigravity", target: app, isApp: true))
            } else if let cli = binary("agy") { result.append(Client(name: "Antigravity", target: cli, isApp: false)) }
            installed = result
        }
    }
}

private struct OpenAgentInstallView: View {
    @State private var message = ""
    @State private var installed: Set<LocalModelClient> = []
    private var brew: String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first {
            FileManager.default.isExecutableFile(atPath: $0)
        }
    }

    var body: some View {
        DisclosureGroup("安装开源客户端") {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(LocalModelClient.allCases) { client in
                    HStack {
                        Text(client.rawValue)
                        Spacer()
                        if installed.contains(client) {
                            Label("已安装", systemImage: "checkmark.circle")
                                .font(.caption).foregroundStyle(LumaTheme.mint)
                        } else if let brew {
                            Button("用 Homebrew 安装") {
                                let formula = client == .openCode ? "opencode" : "aider"
                                Task {
                                    let command = [brew, "install", "--formula", "homebrew/core/" + formula]
                                        .map(SessionTerminal.shellQuoted).joined(separator: " ")
                                    message = await SessionTerminal.launch(command: command)
                                        ? "已打开终端安装 " + client.rawValue + "。安装完成后点「重新检测」。" : "终端未能打开。"
                                }
                            }.buttonStyle(LumaButton())
                            .accessibilityLabel("用 Homebrew 安装 " + client.rawValue)
                        } else {
                            Link("打开安装指南", destination: URL(string: client == .openCode
                                 ? "https://opencode.ai/docs/" : "https://aider.chat/docs/install.html")!)
                        }
                    }
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(LumaTheme.secondary) }
            }.padding(.top, 6)
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
    }

    private func refresh() {
        installed = Set(LocalModelClient.allCases.filter { $0.executable() != nil })
    }
}
