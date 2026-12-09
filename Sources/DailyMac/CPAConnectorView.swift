import AppKit
import SwiftUI

struct CPAConnectorView: View {
    @State private var port = "8317"
    @State private var key = ""
    @State private var audience = CPALocalAPI.Audience.codex
    @State private var catalog: CPALocalAPI.Catalog?
    @State private var listedAudience: CPALocalAPI.Audience?
    @State private var requested = false
    @State private var reader: Task<Void, Never>?
    @State private var expanded = false
    @State private var showScience = false
    @State private var query = ""
    @State private var model = ""
    @State private var message = ""
    @State private var loading = false
    @State private var connected = false
    @State private var launching = false

    private var api:CPALocalAPI? { UInt16(port).flatMap { try? CPALocalAPI(port:$0,key:key) } }
    private var client: ConnectClient? {
        switch audience {
        case .codex: return .codex
        case .claude: return .claude
        case .opencode: return .opencode
        case .gemini: return nil
        }
    }
    private var documentation:URL {
        let path:String
        switch audience {
        case .codex: path = "codex"
        case .claude: path = "claude-code"
        case .opencode: path = "opencode"
        case .gemini: return URL(string: "https://ai.google.dev/api/models")!
        }
        return URL(string:"https://help.router-for.me/agent-client/"+path)!
    }
    var body: some View {
        VStack(alignment:.leading,spacing:13) {
            Label("CLIProxyAPI 账号池",systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
            Text("连接已启动的本机 CPA，使用已授权账号池提供的模型。").foregroundStyle(LumaTheme.secondary)
            HStack {
                Text("127.0.0.1").font(.system(.body,design:.monospaced))
                TextField("端口",text:$port).frame(width:72).accessibilityLabel("本机 CPA 端口").accessibilityIdentifier("cpa.catalog.port")
                SecureField("CPA 客户端 API Key",text:$key).accessibilityIdentifier("cpa.catalog.key")
                Button(loading ? "正在读取…" : (connected ? "刷新模型" : "读取模型")) { probe() }
                    .disabled(api == nil || loading || launching).buttonStyle(LumaButton(primary:true)).accessibilityIdentifier("cpa.catalog.read")
            }.textFieldStyle(.roundedBorder)
            DisclosureGroup(isExpanded: $showScience) {
                if showScience {
                    ClaudeScienceWorkspaceView(cpa: api, initialModel: audience == .claude ? model : "")
                }
            } label: {
                Label("Claude Science · 研究工作区", systemImage: "books.vertical").accessibilityIdentifier("cpa.science")
            }
            GatewayTariffView()
            CPAInstallView(port:UInt16(port)) { endpoint in
                port = String(endpoint.port); key = endpoint.key
            }
            CPACompatibleUpstreamsView()
            if requested {
                HStack {
                    Picker("客户端 / 协议", selection: $audience) {
                        ForEach(CPALocalAPI.Audience.allCases, id: \.self) { Text($0.rawValue) }
                    }.fixedSize().disabled(launching).accessibilityIdentifier("cpa.catalog.audience")
                    if let catalog, listedAudience == audience, !catalog.ids.isEmpty {
                        Picker("模型", selection: $model) {
                            ForEach(catalog.ids, id: \.self) { Text($0).tag($0) }
                        }.accessibilityIdentifier("cpa.catalog.model")
                        if client != nil {
                            Button("在终端启动") { launch() }.disabled(loading || launching || !catalog.ids.contains(model))
                        }
                    }
                }
                if let catalog, listedAudience == audience { directory(catalog) }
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
        .onChange(of:audience) { _,_ in if requested { probe() } }
        .onDisappear { reader?.cancel(); loading = false }
    }
    private func directory(_ listing: CPALocalAPI.Catalog) -> some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                let evidence = listing.evidence == .native ? audience.rawValue + " 清单返回的模型 ID" : "通用模型清单 · 当前协议未核实"
                Text(evidence + " · 未发送推理请求").font(.callout.weight(.medium))
                if let endpoint = api?.endpoint(audience, model: model, catalog: listing) {
                    HStack {
                        Text("POST " + endpoint).font(.caption.monospaced()).textSelection(.enabled)
                        Spacer()
                        copyButton(endpoint, label: "复制端点")
                    }
                }
                if listing.ids.count > 12 { TextField("搜索模型 ID", text: $query).textFieldStyle(.roundedBorder) }
                let matched = listing.ids.filter { query.isEmpty || $0.localizedCaseInsensitiveContains(query) }
                if !matched.isEmpty {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(matched, id: \.self) { id in
                                HStack {
                                    Button { model = id } label: {
                                        Label(id, systemImage: model == id ? "checkmark.circle.fill" : "circle")
                                            .font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                                    }.buttonStyle(.plain).help(id)
                                    Spacer()
                                    copyButton(id, label: "复制模型 ID")
                                }
                            }
                        }
                    }.frame(height: CGFloat(min(matched.count, 6)) * 25)
                } else if !query.isEmpty { Text("没有匹配的模型 ID。").font(.caption) }
                if listing.partial { Text("服务还有后续分页，当前显示已返回的模型。").font(.caption) }
            }.padding(.top, 7)
        } label: { Label("协议模型目录", systemImage: "list.bullet.rectangle") }
        .accessibilityIdentifier("cpa.catalog.directory")
    }

    private func copyButton(_ value: String, label: String) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
        } label: { Image(systemName: "doc.on.doc") }
            .buttonStyle(.borderless).help(label).accessibilityLabel(label)
    }

    private func reset() {
        reader?.cancel()
        catalog = nil; listedAudience = nil; requested = false; loading = false; connected = false
        model = ""; message = ""; query = ""
    }
    private func probe() {
        guard let api else { return }
        reader?.cancel()
        let requestedPort = port, requestedKey = key, kind = audience, preferred = model
        loading = true; requested = true; catalog = nil; listedAudience = nil; model = ""; query = ""; message = ""
        reader = Task { @MainActor in
            do {
                let found = try await api.catalog(for: kind)
                guard !Task.isCancelled, requestedKey == key, requestedPort == port, audience == kind else { return }
                catalog = found; listedAudience = kind; connected = true; loading = false
                model = found.ids.contains(preferred) ? preferred : found.ids.first ?? ""
                if found.evidence == .shared { message = "CPA 返回了通用模型清单，当前客户端的模型 ID 尚未核实。" }
                else { message = found.ids.isEmpty ? "CPA 已连接，该清单暂未返回模型。" : "已读取 \(found.ids.count) 个模型。" }
            } catch {
                guard !Task.isCancelled, requestedKey == key, requestedPort == port, audience == kind else { return }
                connected = false; loading = false; message = error.localizedDescription
            }
        }
    }
    private func launch() {
        guard let api, let client, connected, listedAudience == audience, catalog?.ids.contains(model) == true, let binary = Bundle.main.executableURL?.path else { return }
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
