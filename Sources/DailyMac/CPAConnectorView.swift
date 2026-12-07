import AppKit
import SwiftUI

struct CPAConnectorView: View {
    @State private var port = "8317"
    @State private var key = ""
    @State private var client = ConnectClient.codex
    @State private var models = [String]()
    @State private var model = ""
    @State private var message = ""
    @State private var loading = false
    @State private var connected = false
    @State private var launching = false

    private var api:CPALocalAPI? { UInt16(port).flatMap { try? CPALocalAPI(port:$0,key:key) } }
    private var documentation:URL {
        let path:String
        switch client { case .codex: path = "codex"; case .claude: path = "claude-code"; case .opencode: path = "opencode" }
        return URL(string:"https://help.router-for.me/agent-client/"+path)!
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Label("CLIProxyAPI 账号池",systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
            Text("连接已启动的本机 CPA，使用已授权账号池提供的模型。").foregroundStyle(LumaTheme.secondary)
            HStack {
                Text("127.0.0.1").font(.system(.body,design:.monospaced))
                TextField("端口",text:$port).frame(width:72).accessibilityLabel("本机 CPA 端口")
                SecureField("CPA 客户端 API Key",text:$key)
                Button(loading ? "正在读取…" : (connected ? "刷新模型" : "读取模型")) { probe() }
                    .disabled(api == nil || loading || launching).buttonStyle(LumaButton(primary:true))
            }.textFieldStyle(.roundedBorder)
            GatewayTariffView()
            CPAInstallView(port:UInt16(port)) { endpoint in
                port = String(endpoint.port); key = endpoint.key
            }
            if !models.isEmpty {
                HStack {
                    Picker("客户端",selection:$client) {
                        ForEach(ConnectClient.allCases,id:\.self) { Text($0.rawValue) }
                    }.frame(maxWidth:190)
                    Picker("模型",selection:$model) {
                        ForEach(models,id:\.self) { Text($0).tag($0) }
                    }
                    Button("在终端启动") { launch() }.disabled(loading || launching || !models.contains(model))
                }
            }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(LumaTheme.secondary).textSelection(.enabled) }
            HStack {
                Link("CPA 配置",destination:URL(string:"https://help.router-for.me/configuration/basic")!)
                Link("Codex 授权",destination:URL(string:"https://help.router-for.me/configuration/provider/codex")!)
                Link("Claude 授权",destination:URL(string:"https://help.router-for.me/configuration/provider/claude-code")!)
                Link("客户端说明",destination:documentation)
                Spacer()
                if !key.isEmpty {
                    Button("清除连接") { key = ""; reset() }.disabled(loading || launching)
                }
            }.font(.caption)
        }
        .onChange(of:port) { _,_ in reset() }
        .onChange(of:key) { _,_ in reset() }
    }
    private func reset() { connected = false; models = []; model = ""; message = "" }
    private func probe() {
        guard let api else { return }
        let requestedPort = port, requestedKey = key, preferred = model
        loading = true; reset()
        Task {
            defer { loading = false }
            do {
                let found = try await api.models()
                guard requestedKey == key, requestedPort == port else { return }
                models = found; connected = true
                model = found.contains(preferred) ? preferred : found.first ?? ""
                message = found.isEmpty ? "CPA 已连接，暂未返回可启动的模型。" : "已读取 \(found.count) 个模型。"
            } catch {
                if requestedKey == key && requestedPort == port { message = error.localizedDescription }
            }
        }
    }
    private func launch() {
        guard let api, connected, models.contains(model), let binary = Bundle.main.executableURL?.path else { return }
        let ticket = CPALaunchTicket(client:client,model:model,port:api.port,key:api.key)
        launching = true
        Task {
            defer { launching = false }
            do {
                let id = try await Task.detached { try CPATickets.put(ticket) }.value
                let cmd = SessionTerminal.shellQuoted(binary) + " cpa launch " + id.uuidString
                if await SessionTerminal.launch(command:cmd) { message = "已将 " + ticket.client.rawValue + " 的启动命令交给终端。" }
                else { CPATickets.discard(id); message = "终端未接受启动命令。" }
            } catch { message = error.localizedDescription }
        }
    }
}
