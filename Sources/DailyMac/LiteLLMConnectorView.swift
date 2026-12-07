import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct LiteLLMConnectorView: View {
    @State private var upstream: LiteLLMUpstream = .openai
    @State private var endpoint = LiteLLMUpstream.openai.endpoint
    @State private var alias = "local-agent"
    @State private var model = ""
    @State private var port = "4822"
    @State private var executable: URL? = LiteLLMProfile.findInstalled()
    @State private var message: String?
    @State private var busy = false
    @State private var confirming = false

    private var profile: Result<LiteLLMProfile, Error> {
        Result { try LiteLLMProfile(upstream: upstream, alias: alias, model: model, endpoint: endpoint, port: port) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("跨协议模型接入", systemImage: "point.3.connected.trianglepath.dotted").font(.title3.weight(.semibold))
            Text("用本机 LiteLLM Proxy 将 OpenAI 或 Anthropic 格式的客户端接到你选择的上游。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
                GridRow {
                    Text("上游协议")
                    Picker("上游协议", selection: $upstream) {
                        ForEach(LiteLLMUpstream.allCases) { provider in Text(provider.name).tag(provider) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                GridRow { Text("上游地址"); TextField("HTTPS 或回环地址", text: $endpoint) }
                GridRow { Text("上游模型 ID"); TextField("输入该服务中的模型名", text: $model) }
                GridRow { Text("客户端模型名"); TextField("local-agent", text: $alias) }
                GridRow {
                    Text("监听地址")
                    HStack { Text("127.0.0.1").font(.body.monospaced()); TextField("端口", text: $port).frame(width: 83); Spacer() }
                }
            }.textFieldStyle(.roundedBorder)
            HStack {
                Image(systemName: executable == nil ? "terminal" : "checkmark.circle.fill").foregroundStyle(LumaTheme.mint)
                Text(executable?.path ?? "常用位置未发现 litellm").font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                Spacer()
                Button("选择已安装的程序") { chooseProgram() }
                Link("安装说明", destination: URL(string: "https://docs.litellm.ai/docs/proxy/quick_start")!)
            }
            switch profile {
            case .success(let valid):
                VStack(alignment: .leading, spacing: 6) {
                    Text("终端环境变量").font(.headline)
                    Text(([LiteLLMProfile.clientKey] + (valid.key.map { [$0] } ?? [])).joined(separator: "  ·  ")).font(.callout.monospaced()).textSelection(.enabled)
                    Text("客户端共用本机代理密钥，建议生成一个独立的 sk- 开头的随机值。上游密钥只在 Terminal 的运行环境中设置。")
                        .font(.caption).foregroundStyle(LumaTheme.secondary)
                    Text("OpenAI    http://127.0.0.1:\(valid.port)/v1\nAnthropic http://127.0.0.1:\(valid.port)")
                        .font(.caption.monospaced()).textSelection(.enabled)
                }.padding(13).frame(maxWidth: .infinity, alignment: .leading)
                    .background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 12))
                DisclosureGroup("查看 YAML") {
                    Text(verbatim: valid.yaml).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 5)
                }
                HStack {
                    Button("导出 YAML") { export(valid) }.buttonStyle(LumaButton())
                    Button("在 Terminal 启动") { confirming = true }.buttonStyle(LumaButton(primary: true))
                        .disabled(executable == nil || busy)
                }
                .alert("在 Terminal 启动 LiteLLM？", isPresented: $confirming) {
                    Button("取消", role: .cancel) {}
                    Button("启动") { launch(valid) }
                } message: {
                    Text("监听 127.0.0.1:\(valid.port)，请求将发送至 \(valid.endpoint)。在对应终端窗口按 Control-C 可停止服务。")
                }
            case .failure(let issue):
                Text(issue.localizedDescription).font(.caption).foregroundStyle(LumaTheme.secondary)
            }
            if let message { Text(message).font(.callout).foregroundStyle(LumaTheme.secondary).textSelection(.enabled) }
        }
        .onChange(of: upstream) { _, next in endpoint = next.endpoint; model = ""; message = nil }
    }

    private func chooseProgram() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.prompt = "选择 litellm"
        if panel.runModal() == .OK, let chosen = panel.url {
            guard LiteLLMProfile.installed(chosen) else { message = "请选择已安装环境中的可执行文件 litellm。"; return }
            executable = chosen
            message = nil
        }
    }

    private func export(_ valid: LiteLLMProfile) {
        let panel = NSSavePanel()
        if let yaml = UTType(filenameExtension: "yaml") { panel.allowedContentTypes = [yaml] }
        panel.nameFieldStringValue = "luma-litellm.yaml"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try valid.save(to: url)
            message = "已保存 \(url.path)。手动启动请使用文件首行中的 --host 127.0.0.1。"
        } catch { message = error.localizedDescription }
    }

    private func launch(_ valid: LiteLLMProfile) {
        guard !busy, let executable, LiteLLMProfile.installed(executable) else { message = "请重新选择已安装的 litellm。"; return }
        do {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Luma-LiteLLM-" + UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let file = folder.appendingPathComponent("proxy.yaml")
            try valid.save(to: file)
            let command = valid.launchCommand(executable: executable, config: file)
            busy = true
            Task { @MainActor in
                let sent = await SessionTerminal.launch(command: command)
                busy = false
                if sent { message = "已将启动命令交给 Terminal。请在该窗口查看监听状态或所缺环境变量。" }
                else { try? FileManager.default.removeItem(at: folder); message = "Terminal 未接受启动请求。可导出 YAML 后在终端运行。" }
            }
        } catch { message = error.localizedDescription }
    }
}
