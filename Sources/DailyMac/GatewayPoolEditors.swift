import AppKit
import SwiftUI

struct GatewayIdentityEditor: View {
    @ObservedObject var model:LocalGatewayModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var provider = LocalGatewayProvider.openAI
    @State private var secret = ""
    @State private var customBase = ""
    @State private var formats: Set<GatewayTrack> = [.chat]
    @State private var bearerForMessages = false
    @State private var code = ""
    @State private var oauth:GatewayPKCE?
    @State private var exchanging = false
    @State private var exchangeTask:Task<Void,Never>?
    @State private var issue = ""

    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("添加服务账号").font(.title2.bold())
            TextField("账号名称",text:$name)
            Picker("上游",selection:$provider) { ForEach(LocalGatewayProvider.allCases) { Text($0.rawValue).tag($0) } }
            if provider == .custom {
                TextField("API 基址，例如 https://api.example.com/v1", text: $customBase)
                Text("选择上游原生支持的协议").font(.caption).foregroundStyle(.secondary)
                ForEach(GatewayTrack.allCases) { track in
                    Toggle(track.label, isOn: Binding(get: { formats.contains(track) }, set: {
                        if $0 { formats.insert(track) } else { formats.remove(track) }
                    })).toggleStyle(.checkbox)
                }
                if formats.contains(.messages) { Toggle("Messages 使用 Bearer 认证", isOn: $bearerForMessages) }
            } else { Text(provider.host).font(.caption.monospaced()).foregroundStyle(.secondary) }
            if provider != .ollama {
                if let oauth {
                    SecureField("OpenRouter 一次性授权码",text:$code)
                    Text("在官方页面核对授权并复制一次性授权码，10 分钟内有效。").font(.caption).foregroundStyle(.secondary)
                    Button("改用 API 密钥") { self.oauth = nil; code = ""; issue = "" }.disabled(exchanging)
                    HStack {
                        Button("完成授权并保存") {
                            exchanging = true
                            exchangeTask = Task {
                                defer { exchanging = false }
                                do {
                                    let key = try await oauth.exchange(code.trimmingCharacters(in:.whitespacesAndNewlines),transport:AccountAPI().transport)
                                    try Task.checkCancellation()
                                    try model.add(name:name,provider:.openRouter,secret:key)
                                    clear(); dismiss()
                                } catch { if !Task.isCancelled { issue = error.localizedDescription } }
                            }
                        }.disabled(exchanging || code.isEmpty || name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                        if exchanging { ProgressView().controlSize(.small) }
                    }
                } else {
                    SecureField("账号的 API 密钥",text:$secret)
                    Text("凭证保存在这台 Mac 的系统钥匙串中。").font(.caption).foregroundStyle(.secondary)
                    if provider == .openRouter { Button("在 OpenRouter 授权") {
                        do {
                            let attempt = try GatewayPKCE()
                            guard NSWorkspace.shared.open(attempt.authorization) else { throw GatewayPoolError("未能打开 OpenRouter 官方授权页。") }
                            secret = ""; code = ""; oauth = attempt; issue = ""
                        } catch { issue = error.localizedDescription }
                    } }
                }
            }
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
            HStack {
                Button("取消") { cancel(); dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if oauth == nil {
                    Button("保存账号") {
                        do {
                            try model.add(name:name,provider:provider,secret:provider == .ollama ? "" : secret.trimmingCharacters(in:.whitespacesAndNewlines),
                                          endpoint: provider == .custom ? GatewayCustomEndpoint(base: customBase.trimmingCharacters(in: .whitespacesAndNewlines), tracks: formats, bearerForMessages: bearerForMessages) : nil)
                            clear(); dismiss()
                        } catch { issue = error.localizedDescription }
                    }.disabled(name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || (provider != .ollama && secret.isEmpty))
                }
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width:455)
        .onChange(of:provider) { _,_ in cancel(); issue = "" }
        .onDisappear { cancel() }
    }
    private func clear() { secret = ""; code = ""; oauth = nil }
    private func cancel() { exchangeTask?.cancel(); exchangeTask = nil; exchanging = false; clear() }
}

struct GatewayPlanEditor:View {
    @ObservedObject var model:LocalGatewayModel
    @Environment(\.dismiss) private var dismiss
    @State private var plan:GatewayPlan
    @State private var names:[GatewayTrack:String]
    @State private var issue = ""
    init(model:LocalGatewayModel,plan:GatewayPlan) {
        self.model = model
        _plan = State(initialValue:plan)
        _names = State(initialValue:plan.routes.mapValues { $0.model ?? "" })
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("路由方案").font(.title2.bold())
            Text("同一账号可用于它支持的多条路由。OpenAI 账号可供 Codex 和 OpenCode 共用，Claude Code 使用 Messages 路由。").font(.callout).foregroundStyle(.secondary)
            TextField("方案名称，例如工作账号",text:$plan.name)
            Menu("把账号用于所有兼容路由") {
                ForEach(model.state.identities) { account in
                    let clients = GatewayTrack.allCases.filter { account.supports($0) }.map(\.label).joined(separator:" / ")
                    Button(account.name + " · " + clients) {
                        for track in plan.assignCompatibleRoutes(to:account) { names[track] = "" }
                    }
                }
            }.disabled(model.state.identities.isEmpty)
            ForEach(GatewayTrack.allCases) { track in
                VStack(alignment:.leading,spacing:6) {
                    Text(track.label).font(.headline)
                    if let link = plan.links?[track], let template = model.state.templates.first(where: { $0.id == link.template }) {
                        Text("继承「" + template.name + "」。在此修改账号或模型将解除这个客户端的关联。").font(.caption).foregroundStyle(.secondary)
                    }
                    Picker("服务账号",selection:Binding(get:{plan.routes[track]?.identity},set:{id in
                        plan.routes[track] = id.map { GatewayChoice(identity:$0,model:nil) }
                    })) {
                        Text("关闭此路由").tag(nil as UUID?)
                        ForEach(model.state.identities.filter { $0.supports(track) }) { node in
                            Text(node.name + " · " + node.provider.rawValue).tag(Optional(node.id))
                        }
                    }.labelsHidden()
                    if plan.routes[track] != nil {
                        TextField("上游模型 ID，留空沿用客户端模型",text:Binding(get:{names[track] ?? ""},set:{names[track] = $0}))
                    }
                }
            }
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
            HStack {
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(model.state.active == plan.id && model.port != nil ? "保存并热切换" : "保存方案") {
                    do {
                        var resolved = plan
                        for (track,choice) in plan.routes {
                            let name = (names[track] ?? "").trimmingCharacters(in:.whitespacesAndNewlines)
                            resolved.routes[track] = .init(identity:choice.identity,model:name.isEmpty ? nil : name)
                        }
                        try model.save(resolved); dismiss()
                    } catch { issue = error.localizedDescription }
                }.disabled(plan.name.isEmpty || plan.routes.isEmpty)
            }
        }.textFieldStyle(.roundedBorder).padding(24).frame(width:490)
    }
}
