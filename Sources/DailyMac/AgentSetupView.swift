import AppKit
import SwiftUI

@MainActor
struct AgentSetupView: View {
    var showsTitle = true
    var monitor: AgentDiscoveryMonitor = .shared

    private enum TaskKind: String, CaseIterable {
        case discovery = "客户端", tools = "MCP 工具", local = "本地模型"
        var icon: String {
            switch self {
            case .discovery: return "antenna.radiowaves.left.and.right"
            case .tools: return "wrench.and.screwdriver"
            case .local: return "cpu"
            }
        }
        var identifier: String {
            switch self { case .discovery: return "discovery"; case .tools: return "mcp"; case .local: return "models" }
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
                case .discovery: AgentDiscoveryView(monitor: monitor)
                case .tools:
                    VStack(alignment: .leading, spacing: 12) {
                        MCPAutoSetupView()
                        DisclosureGroup {
                            HarnessWebSetupView().padding(.top, 8)
                        } label: {
                            Text("Harness Web").accessibilityIdentifier("setup.harness.options")
                        }
                    }
                case .local:
                    VStack(alignment: .leading, spacing: 12) {
                        LocalModelAutoSetupView()
                        OpenAgentInstallView()
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }.padding(17)
            .lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
            .onReceive(NotificationCenter.default.publisher(for: .lumaOpenTool)) { notice in
                if notice.object as? String == "agent-setup" { selected = .discovery }
            }
    }
}

private struct HarnessWebSetupView: View {
    @State private var setup = HarnessAutoSetup()
    @State private var observing = HarnessAutoSetup().accountObservationEnabled
    @State private var busy = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if setup.cli != nil {
                Text("在本机启动带栖光 MCP 工具的 Harness Web 工作区。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                Toggle("识别通过栖光启动的 Web 账号", isOn: Binding(
                    get: { observing },
                    set: { enabled in
                        do {
                            try setup.setAccountObservationEnabled(enabled)
                            observing = enabled
                            message = enabled ? "下次从栖光启动 Harness 时生效。" : "已停止记录新的 Web 账号归属。"
                        } catch { message = "未能更新本机账号识别设置。" }
                    }
                )).toggleStyle(.switch).disabled(busy).accessibilityIdentifier("setup.harness.observe")
                HStack {
                    Button("启动 Harness Web", systemImage: "play.fill") { launch() }
                        .buttonStyle(LumaButton(primary: true)).disabled(busy)
                        .accessibilityIdentifier("setup.harness.launch")
                }
            } else {
                Text("安装 DeepSeek Harness 后可启动本机 Web 工作区。")
                    .foregroundStyle(LumaTheme.secondary)
                Link("获取 DeepSeek Harness", destination: URL(string: "https://deepseek.com/harness/")!)
            }
            if !message.isEmpty { Text(message).font(.callout).textSelection(.enabled) }
        }.accessibilityElement(children: .contain).accessibilityIdentifier("setup.harness.panel")
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                setup = HarnessAutoSetup()
                observing = setup.accountObservationEnabled
            }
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
