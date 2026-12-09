import AppKit
import SwiftUI

@MainActor final class LocalGatewayModel: ObservableObject {
    static let shared = LocalGatewayModel()
    @Published private(set) var state: GatewayConfiguration
    @Published private(set) var port: UInt16?
    @Published private(set) var starting = false
    @Published private(set) var requests = 0
    @Published private(set) var failures = 0
    @Published private(set) var bytes = 0
    struct Counts { var success = 0; var failure = 0 }
    @Published private(set) var modelCounts: [String: Counts] = [:]
    @Published private(set) var identityCounts: [UUID: Counts] = [:]
    @Published private(set) var quotas: [UUID:AccountSnapshot] = [:]
    @Published private(set) var checking: Set<UUID> = []
    @Published private(set) var quotaIssues: [UUID:String] = [:]
    @Published private(set) var issue: String?
    private let pool: GatewayPool
    private let vault: GatewaySecrets
    private let api: AccountAPI
    private var server: LocalGatewayServer?
    private var routes: GatewayRoutes?
    private var localKey = ""
    private var generation = UUID()
    private var copiedKeyChange: Int?
    private var quotaBackoff: [UUID:Date] = [:]

    var activePlanName: String? { state.activePlan?.name }
    var configuredPort: UInt16 { state.port }
    var baseURL: String { "http://127.0.0.1:" + String(state.port) }
    init(defaults:UserDefaults = .standard, vault:GatewaySecrets = GatewayKeychain(), api:AccountAPI = .init()) {
        self.vault = vault; self.api = api
        pool = GatewayPool(defaults:defaults,vault:vault)
        state = pool.state
    }

    @discardableResult func add(name:String,provider:LocalGatewayProvider,secret:String,endpoint:GatewayCustomEndpoint? = nil) throws -> GatewayIdentity {
        let account = try pool.add(name:name,provider:provider,secret:secret,endpoint:endpoint)
        state = pool.state
        return account
    }
    func removeIdentity(_ id:UUID) throws {
        try pool.removeIdentity(id); state = pool.state
        quotas.removeValue(forKey:id); quotaIssues.removeValue(forKey:id)
    }
    func save(_ plan:GatewayPlan) throws {
        // Validate/resolve the entire staged plan first. A locked or missing
        // credential must leave both the running routes and persisted plan intact.
        let replacement = server != nil && state.active == plan.id ? try pool.snapshot(pool.preparedEdit(plan),interactive:true) : nil
        try pool.save(plan)
        if let replacement { routes?.replace(replacement) }
        state = pool.state; issue = nil
    }
    func saveTemplate(_ value: GatewayProviderTemplate) throws {
        try changeTemplates { prepare in try pool.saveTemplate(value, beforeCommit: prepare) }
    }

    func distribute(_ id: UUID, to plan: UUID, links: [GatewayTrack: GatewayTemplateLink]) throws {
        try changeTemplates { prepare in try pool.distribute(id, to: plan, links: links, beforeCommit: prepare) }
    }

    private func changeTemplates(_ change: ((GatewayConfiguration) throws -> Void) throws -> Void) throws {
        var replacement: [GatewayTrack:GatewayRoute]?
        try change { next in
            if self.server != nil, let plan = next.activePlan { replacement = try self.pool.snapshot(plan, interactive: true, configuration: next) }
        }
        if let replacement { routes?.replace(replacement) }
        state = pool.state
        issue = nil
    }

    func unlinkTemplate(_ id: UUID, plan: UUID, track: GatewayTrack) throws {
        try changeTemplates { prepare in try pool.unlinkTemplate(id, plan: plan, track: track, beforeCommit: prepare) }
    }
    func removeTemplate(_ id: UUID) throws {
        try changeTemplates { prepare in try pool.removeTemplate(id, beforeCommit: prepare) }
    }
    func select(_ plan:GatewayPlan) throws {
        let replacement = server == nil ? nil : try pool.snapshot(plan,interactive:true)
        try pool.activate(plan.id)
        if let replacement { routes?.replace(replacement) }
        state = pool.state; issue = nil
    }
    func removePlan(_ id:UUID) throws {
        guard server == nil || id != state.active else { throw GatewayPoolError("请先切换到其他方案或停止网关。") }
        try pool.removePlan(id); state = pool.state
    }
    func settings(port:UInt16, resume:Bool) throws {
        guard self.port == nil && !starting || port == state.port else { throw GatewayPoolError("请先停止网关再修改端口。") }
        try pool.settings(port:port,resume:resume); state = pool.state
    }
    func streamUsage(_ enabled: Bool) throws {
        var replacement: [GatewayTrack: GatewayRoute]?
        if server != nil, let plan = state.activePlan {
            replacement = try pool.snapshot(plan,interactive:true).mapValues { old in
                var route = old; route.streamUsage = enabled; return route
            }
        }
        try pool.setStreamUsage(enabled); state = pool.state
        if let replacement { routes?.replace(replacement) }
    }
    func restoreIfEnabled() {
        if state.resume { start(interactive:false) }
    }
    func start(interactive:Bool = true) {
        guard server == nil else { return }
        let id = UUID()
        generation = id; issue = nil
        do {
            guard let plan = state.activePlan else { throw GatewayPoolError("请先添加账号并保存路由方案。") }
            let router = GatewayRoutes(try pool.snapshot(plan,interactive:interactive))
            let bearer = try pool.localToken(interactive:interactive)
            let new = try LocalGatewayServer(routes:router,localKey:bearer,port:state.port,observe:{ receipt in
                Task { do { try await GatewayJournal.shared.append(receipt) }
                       catch { await MainActor.run { LocalGatewayModel.shared.issue = error.localizedDescription } } }
            }) { [weak self] event in
                Task { @MainActor in
                    guard let self, self.generation == id else { return }
                    switch event {
                    case .ready(let value): self.starting = false; self.port = value
                    case .finished(let status, let bytes, let model, let identity):
                        self.requests += 1; self.bytes += bytes
                        if status >= 400 { self.failures += 1 }
                        if let model {
                            if status >= 400 { self.modelCounts[model, default:Counts()].failure += 1 }
                            else { self.modelCounts[model, default:Counts()].success += 1 }
                        }
                        if let identity {
                            if status >= 400 { self.identityCounts[identity, default:Counts()].failure += 1 }
                            else { self.identityCounts[identity, default:Counts()].success += 1 }
                        }
                    case .failed(let conflict):
                        self.close()
                        self.issue = conflict ? "端口 " + String(self.state.port) + " 已被占用，请关闭占用程序或修改端口。" : "无法监听本机端口，请检查网络权限后重试。"
                    }
                }
            }
            server = new; routes = router; localKey = bearer
            requests = 0; failures = 0; bytes = 0; modelCounts = [:]; identityCounts = [:]
            starting = true; new.start()
        } catch { issue = error.localizedDescription }
    }
    func stop() { close(); issue = nil }
    private func close() {
        generation = UUID()
        server?.stop(); server = nil; routes = nil
        localKey = ""; starting = false; port = nil
        if let change = copiedKeyChange, NSPasteboard.general.changeCount == change { NSPasteboard.general.clearContents() }
        copiedKeyChange = nil
    }
    var scienceConnection: CPALocalAPI? {
        guard let port else { return nil }
        return try? CPALocalAPI(port: port, key: localKey)
    }

    func copyKey() {
        guard port != nil else { return }
        let board = NSPasteboard.general
        board.clearContents()
        let item = NSPasteboardItem()
        item.setString(localKey,forType:.string)
        item.setData(Data(),forType:.init("org.nspasteboard.ConcealedType"))
        item.setData(Data(),forType:.init("org.nspasteboard.TransientType"))
        guard board.writeObjects([item]) else { return }
        let change = board.changeCount; copiedKeyChange = change
        Task { try? await Task.sleep(for:.seconds(60)); if board.changeCount == change { board.clearContents() } }
    }
    func refreshQuotas(interactive:Bool) async {
        let identities = state.identities.filter { quotaSource($0) != nil }
        for identity in identities {
            guard !Task.isCancelled else { return }
            if state.identities.contains(identity) { await quota(identity,interactive:interactive) }
        }
    }
    func quota(_ identity:GatewayIdentity, interactive:Bool = true) async {
        if let retry = quotaBackoff[identity.id], Date() < retry { return }
        guard let source = quotaSource(identity), checking.insert(identity.id).inserted else { return }
        quotaIssues.removeValue(forKey:identity.id)
        defer { checking.remove(identity.id) }
        do {
            guard let key = try vault.read(identity.id,interactive:interactive) else { throw AccountFailure.missingKey }
            let result = try await api.snapshot(source,key:key)
            if state.identities.contains(identity) {
                quotas[identity.id] = result; quotaBackoff.removeValue(forKey:identity.id)
            }
        } catch {
            if state.identities.contains(identity), !Task.isCancelled {
                quotaIssues[identity.id] = error.localizedDescription
                if case AccountFailure.limited = error {
                    quotaBackoff[identity.id] = Date().addingTimeInterval(300)
                    quotaIssues[identity.id] = "上游暂时限流，将在 5 分钟后允许再次刷新。"
                }
            }
        }
    }
    func quotaSource(_ identity:GatewayIdentity) -> AccountSource? {
        switch identity.provider { case .openRouter:return .routerKey; case .deepseek:return .deepseek; default:return nil }
    }
}

struct LocalGatewayView: View {
    @ObservedObject private var model = LocalGatewayModel.shared
    @State private var adding = false
    @State private var edit: GatewayPlan?
    @State private var pendingRemoval: Removal?
    @State private var issue = ""
    @State private var port = ""
    @State private var liveQuota = false
    private enum Removal: Identifiable {
        case node(GatewayIdentity), plan(GatewayPlan)
        var id:UUID { switch self { case .node(let n): return n.id; case .plan(let p): return p.id } }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Label("跨客户端账号池",systemImage:"point.3.connected.trianglepath.dotted").font(.title2.bold())
                Spacer()
                if model.starting { ProgressView().controlSize(.small) }
                Button(model.port != nil || model.starting ? "停止网关" : "启动网关") {
                    if model.port != nil || model.starting { model.stop() } else { model.start() }
                }.disabled(model.state.activePlan == nil).buttonStyle(LumaButton(primary:model.port == nil))
            }
            HStack {
                Circle().fill(model.port == nil ? LumaTheme.secondary : LumaTheme.mint).frame(width:7,height:7)
                Text(model.port == nil ? "网关已停止" : "正在监听").font(.caption.bold())
                Text(model.baseURL).font(.caption.monospaced()).textSelection(.enabled)
                Spacer()
                Button("复制本地令牌") { model.copyKey() }.disabled(model.port == nil).help("60 秒后清除剪贴板中的令牌。")
            }
            DisclosureGroup("连接地址与启动设置") {
                VStack(alignment:.leading,spacing:9) {
                    Text("Codex 和 OpenCode 使用 " + model.baseURL + "/v1，Claude Code 使用 " + model.baseURL + "。将同一本地令牌设置为客户端的 LUMA_GATEWAY_KEY 或 ANTHROPIC_AUTH_TOKEN。")
                    HStack { Text("固定端口"); TextField("8766",text:$port).frame(width:80); Button("保存端口") { perform {
                        guard let number = UInt16(port) else { throw GatewayPoolError("输入有效的端口号。") }
                        try model.settings(port:number,resume:model.state.resume)
                    } } }.disabled(model.port != nil || model.starting)
                    Toggle("下次打开栖光时启动网关",isOn:Binding(get:{model.state.resume},set:{value in perform { try model.settings(port:model.state.port,resume:value) } }))
                        .disabled(model.state.activePlan == nil)
                }.font(.caption).padding(.top,6)
            }
            Divider()
            GatewayTemplatesView(model: model)
            CCSwitchImportView(model: model)
            HStack { Text("路由方案").font(.headline); Spacer()
                Button("新建方案") { edit = GatewayPlan(id:UUID(),name:"",routes:[:]) }.disabled(model.state.identities.isEmpty) }
            Text("每个方案可分别为三个客户端选择账号和模型。切换后，新请求立即使用新方案，正在传输的响应继续由原账号完成。").font(.callout).foregroundStyle(LumaTheme.secondary)
            ForEach(model.state.plans) { plan in
                HStack {
                    Image(systemName:model.state.active == plan.id ? "checkmark.circle.fill":"circle").foregroundStyle(model.state.active == plan.id ? LumaTheme.mint:LumaTheme.secondary)
                    VStack(alignment:.leading,spacing:3) {
                        Text(plan.name).font(.headline)
                        Text(GatewayTrack.allCases.compactMap { lane -> String? in
                            guard let choice = plan.routes[lane], let node = model.state.identities.first(where:{$0.id == choice.identity}) else { return nil }
                            return lane.rawValue + " → " + node.name
                        }.joined(separator:" · ")).font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                    Spacer()
                    if model.state.active != plan.id { Button("切换") { perform { try model.select(plan) } } }
                    Button("编辑") { edit = plan }
                    Button { pendingRemoval = .plan(plan) } label:{Image(systemName:"trash")}.help("删除方案")
                }
            }
            Divider()
            HStack { Text("服务账号").font(.headline); Spacer(); Button("添加账号") { adding = true } }
            if model.state.identities.contains(where: { model.quotaSource($0) != nil }) {
                HStack {
                    Toggle("本页每分钟刷新额度",isOn:$liveQuota).toggleStyle(.switch)
                    Spacer()
                    Button("刷新所有额度") { Task { await model.refreshQuotas(interactive:true) } }
                        .disabled(!model.checking.isEmpty)
                }.font(.caption)
            }
            if model.state.identities.isEmpty { Text("添加上游账号后，创建方案并分配给需要的客户端。").font(.callout).foregroundStyle(.secondary) }
            ForEach(model.state.identities) { node in
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(node.name).font(.subheadline.bold()); Text(node.provider.rawValue).font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let counts = model.identityCounts[node.id] { Text("\(counts.success) 成功 · \(counts.failure) 失败").font(.caption.monospacedDigit()) }
                        if model.quotaSource(node) != nil {
                            Button(model.checking.contains(node.id) ? "读取中…" : "查询额度") { Task { await model.quota(node) } }.disabled(model.checking.contains(node.id))
                        }
                        Button { pendingRemoval = .node(node) } label:{Image(systemName:"trash")}.help("删除账号")
                    }
                    if let value = model.quotas[node.id], let source = model.quotaSource(node) {
                        Text(source.title + " · " + value.metrics.map { $0.title + " " + $0.display }.joined(separator:" · ") + " · " + lumaTime(value.updated))
                            .font(.caption).foregroundStyle(.secondary)
                        ForEach(value.notes,id:\.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    }
                    if let err = model.quotaIssues[node.id] { Text(err).font(.caption).foregroundStyle(LumaTheme.warm) }
                }
            }
            Toggle("为 Chat 流请求附加用量（客户端设置优先）",isOn:Binding(get:{ model.state.streamUsage == true },set:{ value in perform { try model.streamUsage(value) } })).font(.callout)
            GatewayTariffView()
            GatewayJournalView(identities:model.state.identities)
            if model.requests > 0 {
                Divider()
                HStack { Text("\(model.requests) 次请求 · \(model.failures) 次失败"); Spacer(); Text(lumaBytes(Int64(model.bytes))+" 响应") }.font(.caption.monospacedDigit())
                if !model.modelCounts.isEmpty { DisclosureGroup("按模型查看") { ForEach(model.modelCounts.keys.sorted(),id:\.self) { name in
                    if let c = model.modelCounts[name] { HStack { Text(name); Spacer(); Text("\(c.success) 成功 · \(c.failure) 失败") }.font(.caption) }
                } } }
            }
            if let notice = model.issue { Text(notice).font(.caption).foregroundStyle(LumaTheme.warm) }
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
        }
        .onAppear { port = String(model.state.port) }
        .task(id:liveQuota) {
            guard liveQuota else { return }
            while !Task.isCancelled {
                await model.refreshQuotas(interactive:false)
                do { try await Task.sleep(for:.seconds(60)) } catch { return }
            }
        }
        .sheet(isPresented:$adding) { GatewayIdentityEditor(model:model) }
        .sheet(item:$edit) { GatewayPlanEditor(model:model,plan:$0) }
        .alert(item:$pendingRemoval) { removal in
            let name:String
            switch removal { case .node(let item):name=item.name; case .plan(let item):name=item.name }
            return Alert(title:Text("移除「" + name + "」？"),primaryButton:.destructive(Text("移除")) { perform {
                switch removal { case .node(let item):try model.removeIdentity(item.id); case .plan(let item):try model.removePlan(item.id) }
            } },secondaryButton:.cancel(Text("取消")))
        }
    }
    private func perform(_ work:() throws -> Void) { do { try work(); issue = "" } catch { issue = error.localizedDescription } }
}
