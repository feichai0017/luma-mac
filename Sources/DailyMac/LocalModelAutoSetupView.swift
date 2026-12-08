import AppKit
import SwiftUI

struct LocalModelAutoSetupView: View {
    @State private var tags: [OllamaLocalTag] = []
    @State private var installed: [LocalModelClient] = []
    @State private var client: LocalModelClient = .openCode
    @AppStorage("autoSetup.ollama.model") private var selected = ""
    @State private var busy = false
    @State private var message = ""
    @State private var online = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("使用本机 Ollama 模型", systemImage: "cpu").font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("重新检测") { Task { await discover() } }.disabled(busy)
            }
            if !tags.isEmpty {
                Picker("模型", selection: $selected) {
                    ForEach(tags) { tag in
                        Text(tag.name + " · " + ByteCountFormatter.string(fromByteCount: tag.size, countStyle: .file)).tag(tag.name)
                    }
                }
            }
            if online, !tags.isEmpty, !installed.isEmpty {
                HStack {
                    Picker("客户端", selection: $client) {
                        ForEach(installed) { Text($0.rawValue).tag($0) }
                    }.fixedSize()
                    Button("选择项目并启动…") { pickProject() }
                        .buttonStyle(LumaButton(primary: true)).disabled(busy)
                }
                Text(client == .openCode ? "本次启动使用独立的 OpenCode 本机档案，模型请求发送到 Ollama。" :
                        "本次启动的主模型、编辑模型和辅助模型都使用所选 Ollama 模型。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
            }
            if !online, !busy, let ollama = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.electron.ollama") ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.ollama.Ollama") {
                Button("打开 Ollama") {
                    NSWorkspace.shared.openApplication(at: ollama, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                        Task { @MainActor in message = error == nil ? "Ollama 启动后可重新检测模型。" : "无法打开 Ollama。" }
                    }
                }
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(LumaTheme.secondary).textSelection(.enabled) }
        }
        .accessibilityIdentifier("agentSetup.localModels")
        .task { await discover() }
    }

    @MainActor private func discover() async {
        guard !busy else { return }; busy = true
        defer { busy = false }
        installed = LocalModelClient.allCases.filter { $0.executable() != nil }
        if !installed.contains(client), let first = installed.first { client = first }
        do {
            let found = try await LocalOllamaClient().tags()
            try Task.checkCancellation()
            tags = found; online = true
            if !found.contains(where: { $0.name == selected }) { selected = found.first?.name ?? "" }
            if found.isEmpty { message = "已连接 Ollama。下载一个本地对话模型后可在这里选择。" }
            else if installed.isEmpty { message = "已发现模型。安装 OpenCode 或 Aider 后可在这里启动。" }
            else { message = "" }
        } catch {
            guard !Task.isCancelled else { return }
            online = false; tags = []
            message = (error as? OllamaSetupError)?.message ?? "还没有连接到本机 Ollama。启动 Ollama 服务后重新检测。"
        }
    }

    @MainActor private func pickProject() {
        guard !busy, let model = tags.first(where: { $0.name == selected }), let binary = client.executable() else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        panel.prompt = "在此项目启动"
        guard panel.runModal() == .OK, let project = panel.url else { return }
        let target = client
        busy = true; message = ""
        Task {
            defer { busy = false }
            do {
                let api = try LocalOllamaClient()
                try await api.verify(model, for: target)
                let command = try await Task.detached(priority: .userInitiated) {
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    let major = target == .openCode ? try LocalOpenCodeProfile.installedMajor(binary: binary, home: home) : 0
                    let launch = try LocalModelLaunch(client: target, binary: binary, major: major, modelName: model.name, server: api, home: home)
                    try launch.profile?.save(home: home)
                    return launch.terminalCommand(directory: project)
                }.value
                guard await SessionTerminal.launch(command: command) else { throw OllamaSetupError("终端未接受启动请求，请检查系统的自动化授权。") }
                message = "已向终端发送 " + target.rawValue + " 启动命令。"
            } catch {
                message = (error as? OllamaSetupError)?.message ?? "启动准备失败，请检查本机服务和客户端后重试。"
            }
        }
    }
}
