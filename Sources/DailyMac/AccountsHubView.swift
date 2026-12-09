import SwiftUI

struct AccountsHubView: View {
    @ObservedObject private var book = AccountBook.shared
    @State private var editor: AccountProfile?
    #if !LUMA_STORE
    @AppStorage(AgentQuotaReport.preference) private var shareCachedQuotas = false
    @AppStorage(AgentConnectionStatus.sharingKey) private var shareLoginObservations = false
    #endif
    @State private var portal: AccountProfile?
    @State private var refreshingAll = false
    @State private var removal: AccountProfile?
    @State private var errorText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("账号与额度").font(.system(size: 25, weight: .bold, design: .rounded))
                    Text("查看订阅、API 余额和最近一次额度记录。").font(.callout).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                if book.state.profiles.contains(where: { $0.source != .manual }) {
                    Button(refreshingAll ? "刷新中…" : "刷新全部账号") {
                        refreshingAll = true
                        Task { await book.refreshAll(); refreshingAll = false }
                    }.buttonStyle(LumaButton()).disabled(refreshingAll)
                }
                #if !LUMA_STORE
                Button {
                    NotificationCenter.default.post(name: .lumaOpenTool, object: "agent-setup")
                } label: { Label("自动检测本机账号", systemImage: "slider.horizontal.3") }
                    .buttonStyle(LumaButton(primary: book.state.profiles.isEmpty)).accessibilityIdentifier("accounts.autoSetup")
                #endif
                Button { editor = AccountProfile(name: "", provider: .codex, source: AccountProvider.codex.sources[0]) } label: {
                    Label("添加账号", systemImage: "plus")
                }.buttonStyle(LumaButton())
            }
            #if !LUMA_STORE
            TrackedAgentAccounts()
            DisclosureGroup("本机账号与会话归属") {
                VStack(alignment: .leading, spacing: 12) {
                    AntigravityTrackingView()
                    Divider()
                    HarnessTrackingView()
                }.padding(.top, 8)
            }.accessibilityIdentifier("accounts.usage.identities")
            #endif
            if book.state.profiles.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Image(systemName: "person.crop.square.stack").font(.system(size: 27)).foregroundStyle(LumaTheme.mint)
                    Text("还没有账号").font(.headline)
                    Text("已在终端登录？点「自动检测本机账号」。要连接其他订阅或 API 余额，点「添加账号」。")
                        .font(.callout).foregroundStyle(LumaTheme.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).accountPanel()
            } else if let active = book.active {
                if book.state.profiles.count > 1 {
                    QuotaSummaryGrid(book:book)
                }
                ScrollView(.horizontal) {
                    HStack(spacing: 8) {
                        ForEach(book.state.profiles) { profile in
                            Button {
                                do { try book.activate(profile.id) } catch { errorText = error.localizedDescription }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: active.id == profile.id ? "checkmark.circle.fill" : "person.crop.circle")
                                    Text(profile.name).lineLimit(1)
                                }.padding(.horizontal, 13).padding(.vertical, 8)
                                    .foregroundStyle(active.id == profile.id ? LumaTheme.mint : LumaTheme.secondary)
                                    .background(Capsule().fill(active.id == profile.id ? LumaTheme.mint.opacity(0.13) : .white.opacity(0.045)))
                            }.buttonStyle(.plain).help(profile.provider.title)
                        }
                    }
                }.scrollIndicators(.hidden)
                VStack(alignment: .leading, spacing: 17) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("正在查看 · " + active.provider.title).font(.caption.weight(.semibold)).foregroundStyle(LumaTheme.mint)
                            Text(active.name).font(.system(size: 24, weight: .bold, design: .rounded)).lineLimit(2)
                            if !active.plan.isEmpty { Text(active.plan).foregroundStyle(LumaTheme.secondary) }
                        }
                        Spacer()
                        Link(destination: active.provider.dashboard) { Label("官方页面", systemImage: "arrow.up.right.square") }
                        Menu {
                            Button("编辑账号") { editor = active }
                            Button("移除账号", role: .destructive) { removal = active }
                        } label: { Image(systemName: "ellipsis.circle") }
                            .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("账号操作")
                    }
                    if !active.metricList.isEmpty {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 143), spacing: 10)], alignment: .leading, spacing: 10) {
                            ForEach(Array(active.metricList.enumerated()), id: \.offset) { _, metric in
                                VStack(alignment: .leading, spacing: 7) {
                                    Text(metric.title).font(.caption).foregroundStyle(LumaTheme.secondary)
                                    Text(metric.display).font(.system(size: 19, weight: .semibold, design: .rounded))
                                        .monospacedDigit().lineLimit(2).minimumScaleFactor(0.72)
                                }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                                    .background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                            }
                        }
                    }
                    Button("在独立窗口打开此账号的官方用量页") { portal = active }
                    #if !LUMA_STORE
                    if let source = UsageAnalyticsSource(rawValue: active.provider.rawValue) {
                        AccountUsageSummary(profile: active.id, name: active.name, source: source).id(active.id)
                    }
                    Toggle("在 Mac 菜单栏单独显示此账号", isOn: Binding(get: { active.pinnedToMenu == true }, set: { pinned in
                        do { try book.pinToMenu(active.id, pinned: pinned) } catch { errorText = error.localizedDescription }
                    }))
                    if active.provider == .codex || active.provider == .antigravity {
                        AccountCPASyncView(profile: active).id(active.id)
                    }
                    if active.source.usesLocalProfile { QuotaProfileControls(profile:active) }
                    #endif
                    if let percent = active.manualPercent {
                        ProgressView(value: NSDecimalNumber(decimal: percent).doubleValue, total: 100)
                            .tint(active.warning == nil ? LumaTheme.mint : LumaTheme.warm)
                            .accessibilityLabel("手动记录的额度使用率")
                    }
                    if active.provider == .warp {
                        Link("在 Warp 打开用量", destination: URL(string: "warp://settings/billing_and_usage")!)
                    }
                    if active.source == .manual {

                        if let reset = active.manualReset {
                            Label("记录的重置时间  " + lumaTime(reset), systemImage: "calendar.badge.clock")
                        }
                        if active.manualPercent == nil && active.manualReset == nil {
                            Text(active.provider.manualHint).foregroundStyle(LumaTheme.secondary)
                        }
                    } else if let snapshot = active.snapshot {
                        ForEach(snapshot.notes, id: \.self) { Text($0).font(.callout).foregroundStyle(LumaTheme.secondary) }
                    } else { Text("手动刷新后会显示服务商返回的数据。").foregroundStyle(LumaTheme.secondary) }
                    if let warning = active.warning {
                        Label(warning, systemImage: "bell.badge.fill").foregroundStyle(LumaTheme.warm).font(.callout)
                    }
                    if let next = active.nextRefresh, let minutes = active.refreshMinutes {
                        Label("每 \(minutes) 分钟后台刷新 · 下次 " + lumaTime(next), systemImage: "clock.arrow.circlepath")
                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                    if let error = book.errors[active.id] {
                        Label(error, systemImage: "exclamationmark.circle").foregroundStyle(LumaTheme.warm).font(.callout)
                    }
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(active.source.title).font(.caption.bold())
                            if let date = active.source == .manual ? active.manualObserved : active.snapshot?.updated {
                                Text("记录于 " + lumaTime(date)).font(.caption).foregroundStyle(LumaTheme.secondary)
                            }
                        }
                        Spacer()
                        if active.source == .manual {
                            Button("更新记录") { editor = active }.buttonStyle(LumaButton())
                        } else {
                            Button {
                                Task { await book.refresh(active.id) }
                            } label: {
                                Label(book.refreshing.contains(active.id) ? "正在刷新" : "刷新", systemImage: "arrow.clockwise")
                            }.buttonStyle(LumaButton()).disabled(book.refreshing.contains(active.id))
                        }
                    }
                }.accountPanel()
            }
            #if !LUMA_STORE
            DefaultClientSwitchView(book:book)
            Toggle("允许本机 Agent 读取已记录的额度和时间",isOn:$shareCachedQuotas)
                .help("本机 MCP 或 CLI 可读取额度、记录时间及同客户端档案的配额建议。账号名称、登录邮箱和凭证只保留在账户页。")
            Toggle("允许本机 Agent 查询后台检测状态", isOn: $shareLoginObservations)
                .help("共享客户端是否已安装、是否跟踪、最近一次登录核对结果及时间。")
            RemoteQuotaView()
            AccountLocalQuotaView()
            #endif
        }
        .sheet(item:$portal) { AccountPortal(profile:$0) }
        .sheet(item: $editor) { profile in
            AccountEditor(initial: profile, isNew: !book.state.profiles.contains(where: { $0.id == profile.id })) { profile, key in
                try book.save(profile, credential: key)
            }
        }
        .alert("移除这个账号？", isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }), presenting: removal) { profile in
            Button("取消", role: .cancel) { removal = nil }
            Button("移除", role: .destructive) {
                Task {
                    do {
                        try await book.removeWithWebSession(profile.id) {
                            try await QuotaBrowser.erase(profile.id)
                            #if !LUMA_STORE
                            if let client = DefaultClientSwitch.Client.allCases.first(where:{ $0.accepts(profile) }) {
                                let store = DefaultClientSwitch()
                                let choice = try store.choice(client)
                                if choice.current == profile.id { try store.select(client,id:nil,expected:choice) }
                            }
                            #endif
                        }
                        UserDefaults.standard.removeObject(forKey:"defaultClient.identity." + profile.id.uuidString)
                    } catch { errorText = "移除未完成。" + error.localizedDescription }
                }
                removal = nil
            }
        } message: { profile in Text("移除「" + profile.name + "」的计量、网页会话及专属钥匙串条目。" + (profile.source.usesLocalProfile ? "官方 CLI 的登录与历史保留在档案目录；若需退出登录，可先在该档案使用官方退出命令。" : "")) }
        .alert("无法更新账号", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") { errorText = nil }
        } message: { Text(errorText ?? "") }
    }
}

private struct AccountEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var profile: AccountProfile
    @State private var credential = ""
    @State private var percent: String
    @State private var threshold: String
    @State private var useReset: Bool
    @State private var reset: Date
    @State private var observed: Date
    @State private var errorText: String?
    let isNew: Bool
    let save: (AccountProfile, String) throws -> Void

    init(initial: AccountProfile, isNew: Bool, save: @escaping (AccountProfile, String) throws -> Void) {
        _profile = State(initialValue: initial)
        _percent = State(initialValue: initial.manualPercent.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
        _threshold = State(initialValue: initial.threshold.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
        _useReset = State(initialValue: initial.manualReset != nil)
        _reset = State(initialValue: initial.manualReset ?? Date())
        _observed = State(initialValue: initial.manualObserved ?? Date())
        self.isNew = isNew
        self.save = save
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(isNew ? "添加账号" : "编辑账号").font(.title2.weight(.bold))
            Form {
                TextField("账号名称", text: $profile.name, prompt: Text("例如「个人」或「工作」"))
                Picker("服务商", selection: $profile.provider) {
                    ForEach(AccountProvider.allCases) { Text($0.title).tag($0) }
                }.disabled(!isNew)
                TextField("套餐（可选）", text: $profile.plan, prompt: Text("例如 Pro"))
                Picker("数据源", selection: $profile.source) {
                    ForEach(profile.source == .nativeLogin ? [.nativeLogin] : profile.provider.sources, id: \.self) { Text($0.title).tag($0) }
                }.disabled(!isNew || profile.provider.sources.count == 1)
                Text(profile.source == .manual ? profile.provider.manualHint : profile.source.hint).font(.caption).foregroundStyle(.secondary)
                if profile.source == .manual {
                    TextField("已用额度 (%)", text: $percent, prompt: Text("0–100，可留空"))
                    if !percent.isEmpty || useReset {
                        HStack {
                            DatePicker("记录时间", selection: $observed, in: ...Date(), displayedComponents: [.date, .hourAndMinute])
                            Button("此刻") { observed = Date() }
                        }
                    }
                    Toggle("记录重置时间", isOn: $useReset)
                    if useReset { DatePicker("重置时间", selection: $reset, displayedComponents: [.date, .hourAndMinute]) }
                } else {
                    Picker("后台刷新", selection: $profile.refreshMinutes) {
                        Text("关闭").tag(Int?.none)
                        ForEach(AccountProfile.intervals, id: \.self) { Text("每 \($0) 分钟").tag(Optional($0)) }
                    }
                    #if !LUMA_STORE
                    if [.geminiQuota, .antigravityQuota].contains(profile.source) {
                        GoogleQuotaLoginButton(credential: $credential)
                    }
                    #endif
                    if let label = ProviderUsage.scopeLabel(profile.source) {
                        TextField(label, text: Binding(get: { profile.quotaScope ?? "" }, set: { profile.quotaScope = $0 }))
                    }
                    if !profile.source.usesLocalProfile && profile.source != .cursorWeb && profile.source != .nativeLogin { SecureField(isNew ? (ProviderUsage.usesAccessToken(profile.source) ? "OAuth 访问令牌" : "API 密钥") : "更换凭据", text: $credential,
                                prompt: Text(isNew ? "保存在本机钥匙串" : "留空沿用已有密钥")) }
                }
                if profile.source != .nativeLogin || profile.provider == .codex { TextField(thresholdLabel, text: $threshold, prompt: Text("可留空")) }
                if profile.source != .manual && !threshold.isEmpty {
                    Toggle("达到阈值时发系统通知", isOn: Binding(get: { profile.notifyOnThreshold == true }, set: { enabled in
                        if enabled {
                            Task {
                                if await AccountNotification.request() { profile.notifyOnThreshold = true }
                                else { errorText = "请在系统设置的通知中允许栖光发送提醒。" }
                            }
                        } else { profile.notifyOnThreshold = false }
                    }))
                }
                if profile.source == .deepseek {
                    Picker("提醒币种", selection: $profile.thresholdUnit) {
                        Text("USD").tag("USD")
                        Text("CNY").tag("CNY")
                    }
                }
            }.formStyle(.grouped)
            if let errorText { Text(errorText).foregroundStyle(LumaTheme.warm).font(.callout) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    do {
                        var edited = profile
                        edited.manualPercent = edited.source == .manual ? try parse(percent) : nil
                        edited.manualReset = useReset && edited.source == .manual ? reset : nil
                        edited.manualObserved = edited.source == .manual && (edited.manualPercent != nil || edited.manualReset != nil) ? observed : nil
                        edited.threshold = try parse(threshold)
                        if edited.threshold == nil || edited.source == .manual { edited.notifyOnThreshold = nil }
                        try save(edited, credential)
                        credential = ""
                        dismiss()
                    } catch { errorText = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 510, height: 555)
        .onChange(of: profile.provider) { _, _ in profile.source = profile.provider.sources[0]; credential = ""; threshold = "" }
        .onChange(of: profile.source) { _, _ in credential = ""; threshold = ""; profile.thresholdUnit = "USD"; profile.quotaScope = nil; profile.refreshMinutes = nil; profile.notifyOnThreshold = nil }
    }

    private var thresholdLabel: String {
        switch profile.source {
        case .factoryPersonal: return "月度用量提醒 (FSC)"
        case .manual, .nativeLogin, .codexLive, .claudeStatus, .kimiCN, .kimiGlobal, .minimaxPlan, .cursorWeb, .warpCredits, .kiroCredits, .geminiQuota, .antigravityQuota, .opencodeGo, .factoryLimits: return "使用率提醒 (%)"
        case .openAICost, .githubCredits: return "月费用提醒 (USD)"
        case .deepseek: return "低余额提醒"
        default: return "低余额提醒 (USD)"
        }
    }

    private func parse(_ text: String) throws -> Decimal? {
        let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { return nil }
        guard raw.range(of: #"^[0-9]+(?:[.,][0-9]+)?$"#, options: .regularExpression) != nil,
              let value = Decimal(string: raw.replacingOccurrences(of: ",", with: "."), locale: Locale(identifier: "en_US_POSIX")) else { throw AccountFailure.input }
        return value
    }
}

extension View {
    fileprivate func accountPanel() -> some View {
        padding(18).lumaGlassSurface(tint: LumaTheme.mint, radius: 19)
    }
}

#if !LUMA_STORE
private struct AccountLocalQuotaView: View {
    @AppStorage(AccountLocalQuota.cacheKey) private var cache: Data?
    private var snapshot: AccountLocalQuota? { cache.flatMap { try? JSONDecoder().decode(AccountLocalQuota.self, from: $0) } }
    @State private var loading = false
    @State private var scanned = false

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Label("本机 Codex 配额", systemImage: "gauge.with.dots.needle.50percent").font(.headline)
                Spacer()
                Button(loading ? "读取中" : "读取快照") {
                    loading = true
                    Task {
                        let value = await Task.detached(priority: .utility) { AccountLocalQuota.latest() }.value
                        if let value { cache = try? JSONEncoder().encode(value) }
                        scanned = value == nil
                        loading = false
                    }
                }.buttonStyle(.bordered).disabled(loading)
            }
            if let snapshot {
                Text((snapshot.plan.map { $0 + " · " } ?? "") + "日志记录于 " + lumaTime(snapshot.observed))
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                ForEach(Array(snapshot.windows.enumerated()), id: \.offset) { _, window in
                    HStack {
                        Text(window.title)
                        Spacer()
                        Text(window.used.formatted(.number.precision(.fractionLength(0...2))) + "% 已用")
                            .monospacedDigit()
                    }.font(.callout)
                    ProgressView(value: window.used, total: 100).tint(LumaTheme.lavender)
                    if let reset = window.reset {
                        Text("记录的重置时间 " + lumaTime(reset)).font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                }
            }
            if scanned { Text("本次未读到近期会话的配额快照。").font(.callout) }
            Text("按需读取近期 Codex 会话中记录的限额；快照可能已过期，日志未提供可核实的账号归属。")
                .font(.caption).foregroundStyle(LumaTheme.secondary)
        }.accountPanel()
    }
}
#endif
