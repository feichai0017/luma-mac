import AppKit
import SwiftUI

struct AgentConnectView: View {
    @State private var client: ConnectClient = .codex
    @State private var section = 5
    @State private var endpoint = "https://api.openai.com/v1"
    @State private var model = ""
    @State private var envKey = "OPENAI_API_KEY"
    @State private var copied = false
    @State private var saved: [SavedModelEndpoint] = (UserDefaults.standard.data(forKey:"modelEndpoints.v1").flatMap { try? JSONDecoder().decode([SavedModelEndpoint].self,from:$0) } ?? [])
    @State private var launchRequest: SavedModelEndpoint?
    @State private var feedback = ""
    private var draft: SavedModelEndpoint { .init(client:client,endpoint:endpoint,model:model,env:envKey) }
    private func persist() { if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data,forKey:"modelEndpoints.v1") } }
    private var config: String? {
        if section == 0 {
            return AgentClientConfig.mcp(for:client,executable:Bundle.main.executableURL?.path ?? CommandLine.arguments[0])
        }
        return AgentClientConfig.model(for:client,endpoint:endpoint,model:model,env:envKey)
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            Picker("接入方式",selection:$section) {
                Text("自动接入").tag(5); Text("MCP 配置").tag(0); Text("客户端模型配置").tag(1); Text("本地 API 网关").tag(2); Text("跨协议连接").tag(3); Text("CPA 订阅池").tag(4)
            }.pickerStyle(.segmented).labelsHidden()
            if section == 5 { AgentSetupView(showsTitle: false) }
            else if section == 4 {
                CPAConnectorView()
                GatewayPeerTunnelView()
                DisclosureGroup("Claude Desktop 第三方网关") { ClaudeDesktopSetupView() }
            }
            else if section == 3 { LiteLLMConnectorView() }
            else if section == 2 {
                VStack(alignment:.leading,spacing:14) {
                    LocalGatewayView()
                    GatewayQuickStartView()
                    GatewayPeerTunnelView()
                }
            }
            else {
                HStack {
                    Label(section == 0 ? "让 Agent 查询这台 Mac" : "连接模型端点",systemImage:section == 0 ? "terminal" : "point.3.connected.trianglepath.dotted")
                        .font(.title2.bold()); Spacer()
                    Picker("客户端",selection:$client) { ForEach(ConnectClient.allCases,id:\.self) { Text($0.rawValue) } }.frame(maxWidth:190)
                }
                if section == 0 {
                    DisclosureGroup("发现和登记 MCP 服务与 Skills") { AgentToolCatalogView(client: client) }
                    Text("客户端通过标准输入输出连接栖光，可查询维护建议、运行表现、Git 工作树和项目成本。配额与账号建议沿用账户页的共享设置。").foregroundStyle(LumaTheme.secondary)
                } else {
                    Text(client == .codex ? "选择兼容 Responses API 的端点，API Key 从指定环境变量读取。" : client == .claude ? "选择 Anthropic Messages 端点。请在启动客户端的环境中设置 ANTHROPIC_API_KEY。" : "选择兼容 OpenAI Chat Completions 的端点，密钥从指定环境变量读取。").foregroundStyle(LumaTheme.secondary)
                    HStack {
                        Button("使用本机账号池") { section = 2 }
                        Menu("已存端点") {
                            ForEach(saved.filter { $0.client == client }) { profile in
                                Button(profile.model + " · " + (URL(string:profile.endpoint)?.host ?? "")) { endpoint = profile.endpoint; model = profile.model; envKey = profile.env }
                            }
                        }.disabled(!saved.contains { $0.client == client })
                        Button("保存端点") {
                            saved.removeAll { $0.client == client && $0.endpoint == endpoint && $0.model == model }
                            saved.append(draft); persist(); feedback = "已保存到这台 Mac。"
                        }.disabled(config == nil)
                        if saved.contains(where:{ $0.client == client && $0.endpoint == endpoint && $0.model == model }) {
                            Button("移除已存端点") { saved.removeAll { $0.client == client && $0.endpoint == endpoint && $0.model == model }; persist(); feedback = "已移除端点。" }
                        }
                    }
                    Grid(alignment:.leading,horizontalSpacing:12,verticalSpacing:9) {
                        GridRow { Text("服务地址"); TextField("HTTPS 服务地址",text:$endpoint) }
                        GridRow { Text("模型 ID"); TextField("填写上游支持的模型",text:$model) }
                        if client != .claude { GridRow { Text("密钥变量名"); TextField("变量名",text:$envKey) } }
                    }.textFieldStyle(.roundedBorder)
                }
                if let config {
                    Text(config).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(15)
                        .background(Color.black.opacity(0.23),in:RoundedRectangle(cornerRadius:12))
                    HStack {
                        Text(destination).font(.caption).foregroundStyle(LumaTheme.secondary)
                        Spacer()
                        if section == 1 { Button("在终端启动") { launchRequest = draft }.buttonStyle(LumaButton()) }
                        Button(copied ? "已复制" : "复制配置片段") {
                            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(config,forType:.string); copied = true
                        }.buttonStyle(LumaButton(primary:true))
                    }
                } else { Text("填写有效的端点、模型 ID 与变量名后即可复制配置。").foregroundStyle(LumaTheme.secondary) }
                if !feedback.isEmpty { Text(feedback).font(.caption).foregroundStyle(LumaTheme.secondary) }
            }
        }.alert(item:$launchRequest) { profile in
            Alert(title:Text("使用此端点启动 " + profile.client.rawValue + "？"),
                  message:Text("服务地址 " + profile.endpoint + "\n模型 " + profile.model + "\n密钥来自终端环境变量 " + profile.env + "。配置仅作用于这次启动。"),
                  primaryButton:.default(Text("在终端启动")) {
                      if let command = profile.command { Task { feedback = await SessionTerminal.launch(command:command) ? "已将启动命令交给终端。" : "终端未接受命令。" } }
                  },secondaryButton:.cancel(Text("取消")))
        }.padding(20).lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
        .onChange(of:config) { _,_ in copied = false }
        .onChange(of:client) { _,next in
            endpoint = next == .claude ? "https://api.anthropic.com" : "https://api.openai.com/v1"
            envKey = next == .claude ? "ANTHROPIC_API_KEY" : "OPENAI_API_KEY"
            model = ""
        }
    }
    private var destination: String {
        switch client {
        case .codex: return "合并到 ~/.codex/config.toml"
        case .claude: return section == 0 ? "合并到项目的 .mcp.json" : "合并到 ~/.claude/settings.json"
        case .opencode: return "合并到项目的 opencode.json"
        }
    }
}
