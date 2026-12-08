import SwiftUI
import AppKit

enum LumaPage: String, CaseIterable, Identifiable {
    case overview, storage, agents, care, tools, sessions, accounts, artifacts, connect, growth, recovery, projectCosts
    static let mac: [Self] = [.overview, .storage, .growth, .recovery, .care, .tools]
    static let studio: [Self] = [.agents, .projectCosts, .sessions, .artifacts, .accounts, .connect]
    var id: Self { self }
    var item: (String, String, KeyEquivalent, String) {
        switch self {
        case .growth: return ("空间增长排行", "chart.line.uptrend.xyaxis", "g", "项目 文件 增长 历史 磁盘 变化")
        case .recovery: return ("清理恢复", "arrow.uturn.backward.circle", "r", "撤销 放回 废纸篓 收据 恢复记录")
        case .projectCosts: return ("项目成本", "chart.bar.doc.horizontal", "p", "费用 AI 成本 预算 仓库 开销 budget")
        case .overview: return ("总览", "square.grid.2x2", "1", "首页 日常 Mac 日历 每日 使用记录 calendar")
        case .storage: return ("空间清理", "internaldrive", "2", "磁盘 缓存 storage")
        case .agents: return ("用量分析", "chart.xyaxis.line", "3", "token 费用 AI Usage 模型 趋势 DeepSeek Harness")
        case .care: return ("文件与应用", "folder", "4", "应用管理 查重 文件")
        case .tools: return ("工具箱", "wrench.and.screwdriver", "5", "PureMac 维护 软件更新 云盘 邮件")
        case .sessions: return ("会话库", "text.bubble", "6", "codex claude 聊天 恢复 历史 session")
        case .accounts: return ("账户与配额", "person.crop.circle", "7", "余额 额度 账号 限额 API 费用")
        case .artifacts: return ("产物清理", "shippingbox", "8", "开发 Agent 缓存 临时文件 inventory")
        case .connect: return ("Agent 接入", "point.3.connected.trianglepath.dotted", "9", "MCP CLI 模型 路由 配置 接口")
        }
    }
    var label: String { item.0 }
    var icon: String { item.1 }
    var shortcut: KeyEquivalent { item.2 }
    var modifiers: EventModifiers { [.growth, .recovery, .projectCosts].contains(self) ? [.command, .shift] : .command }
    var shortcutLabel: String { (modifiers.contains(.shift) ? "⇧⌘" : "⌘") + String(shortcut.character).uppercased() }
    var accent: Color {
        switch self {
        case .growth: return LumaTheme.mint
        case .recovery: return LumaTheme.lavender
        case .projectCosts: return LumaTheme.warm
        default: return Self.studio.contains(self) ? LumaTheme.mint : LumaTheme.lavender
        }
    }

}

struct RootView: View {
    private let engine: MacEngine
    let previewLedger: UsageLedger?
    @StateObject private var toolNavigation: ToolLibraryNavigation
    @State private var page: LumaPage
    @State private var calendarFocus: Date?
    @State private var calendarVisit = UUID()
    @State private var scrollToCalendar: Bool
    @State private var selected = Set<String>()
    @State private var showingPlan = false
    @State private var reviewItems: [CacheItem] = []
    @State private var storageScope: StorageScope = .all
    @State private var sourceDetails = false
    @State private var analyticsSection = 0
    @State private var artifactSection = 0
    @State private var searching = false
    @State private var nextPageBelow = true
    @State private var backVisits: [WorkspaceVisit] = []
    @State private var forwardVisits: [WorkspaceVisit] = []
    @Namespace private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(initialPage: LumaPage = .overview, engine: MacEngine, initialCalendarDate: Date? = nil, previewLedger: UsageLedger? = nil,
         toolNavigation: ToolLibraryNavigation? = nil) {
        _toolNavigation = StateObject(wrappedValue: toolNavigation ?? ToolLibraryNavigation())
        self.previewLedger = previewLedger
        self.engine = engine
        _calendarFocus = State(initialValue: initialCalendarDate)
        _scrollToCalendar = State(initialValue: initialCalendarDate != nil)
        _page = State(initialValue: initialCalendarDate == nil ? initialPage : .overview)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 192)
            Rectangle().fill(.white.opacity(0.09)).frame(width: 1).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                ZStack {
                    if page == .tools {
                        ToolLibrary(navigation: toolNavigation)
                    } else if page == .recovery {
                        AgentCleanupHistoryView().padding(.horizontal, 24)
                    } else {
                        scrollingWorkspace
                    }
                }
                .id(page)
                .transition(reduceMotion ? .identity : .asymmetric(
                    insertion: .opacity.combined(with: .offset(y: nextPageBelow ? 10 : -10)),
                    removal: .opacity
                ))
            }
            .frame(maxWidth: .infinity,maxHeight: .infinity)
        }
        .background { WorkspaceBackdrop() }
        .environment(\.locale,Locale(identifier:"zh_CN"))
        .foregroundStyle(LumaTheme.text).preferredColorScheme(.dark).tint(LumaTheme.lavender)
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenPage)) { event in
            if let date = event.object as? Date {
                calendarFocus = date
                calendarVisit = UUID()
                scrollToCalendar = true
                go(.overview)
            } else if let id = event.object as? String, let destination = LumaPage(rawValue: id) { go(destination) }
        }
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenUsage)) { _ in go(.agents) }
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenTool)) { notice in
            if let link = notice.object as? MaintenanceReviewLink {
                if toolNavigation.open("agent-review", review: link) { go(.tools) }
            } else if let route = notice.object as? String, toolNavigation.open(route) { go(.tools) }
        }
        .sheet(isPresented:$searching) {
            WorkspaceSearch { destination in
                searching = false
                switch destination {
                case .page(let next):
                    if next == .tools { toolNavigation.backToLibrary() }
                    go(next)
                case .tool(let tool):
                    if toolNavigation.open(tool.id) { go(.tools) }
                }
            }
        }
        .onReceive(engine.$lastScan.dropFirst()) { _ in selected.removeAll() }
        .sheet(isPresented: $showingPlan) {
            CleanupPreview(items: reviewItems) { changed in
                showingPlan = false
                if changed {
                    selected.removeAll()
                    if engine.isScanning { engine.cancelScan() }
                    engine.startScan()
                }
            }
        }
        .frame(minWidth: 910, minHeight: 598)
    }

    private var scrollingWorkspace: some View {
        ScrollViewReader { proxy in
            workspaceScrollView.task(id: calendarVisit) {
                guard page == .overview, scrollToCalendar else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                proxy.scrollTo("overview.agent-calendar", anchor: .top)
                scrollToCalendar = false
            }
        }
    }

    private var workspaceScrollView: some View {
        ScrollView {
            Group {
                switch page {
                case .overview:
                    OverviewWorkspace(engine: engine, ledger: previewLedger ?? .shared, calendarFocus: calendarFocus,
                                      calendarVisit: calendarVisit) { destination in
                        if destination == .agents { analyticsSection = 0 }
                        go(destination)
                    }
                case .storage:
                    StorageView(engine: engine, selected: $selected, scope: $storageScope) {
                        reviewItems = engine.items.filter { selected.contains($0.id) }
                        showingPlan = true
                    }
                case .agents:
                    VStack(alignment:.leading,spacing:17) {
                        StudioHeader { go(.artifacts) }
                        Picker("分析维度",selection:$analyticsSection) {
                            Text("Token 与费用").tag(0); Text("工具调用").tag(1); Text("运行表现").tag(2)
                        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 300)
                            .accessibilityIdentifier("studio.dimension")
                        Group {
                            if analyticsSection == 0 {
                                UsageAnalyticsView(ledger: previewLedger ?? .shared,
                                    gatewayURL: previewLedger?.home.appendingPathComponent("Library/Application Support/Luma/Gateway/requests.sqlite3") ?? GatewayUsageReport.databaseURL)
                            } else if analyticsSection == 2 { AgentRuntimeView() } else {
                                CallActivityView()
                            }
                        }
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: analyticsSection)
                        DisclosureGroup("本机数据位置与会话累计量", isExpanded:$sourceDetails) {
                            if sourceDetails { AgentUsageView(engine: engine) { scope in go(.storage, scope:scope) } }
                        }.onChange(of:sourceDetails) { _,expanded in if expanded { engine.loadUsage() } }
                    }
                case .sessions: SessionLibraryView {
                    if toolNavigation.open("archived-sessions") { go(.tools) }
                }
                case .accounts: AccountsHubView()
                case .artifacts:
                    VStack(alignment:.leading,spacing:16) {
                        Picker("盘点内容",selection:$artifactSection) {
                            Text("缓存").tag(0); Text("项目产物").tag(1); Text("工作树").tag(2); Text("本地模型").tag(3)
                        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:430)
                            .accessibilityIdentifier("artifacts.scope")
                        if artifactSection == 0 { MaintenanceReviewView() }
                        else if artifactSection == 1 { ProjectBuildReviewView() }
                        else if artifactSection == 2 { WorktreeAuditView() }
                        else { LocalModelsView() }
                    }
                case .connect: AgentConnectView()
                case .care: CareCenterView()
                case .growth: GrowthRankingView()
                case .projectCosts: ProjectCostView(ledger: previewLedger ?? .shared)
                case .recovery, .tools: EmptyView()
                }
            }
            .frame(maxWidth: 1120, alignment: .leading)
            .padding(.horizontal, 30).padding(.top, 4).padding(.bottom, 25)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .scrollIndicators(.automatic)
    }

    private struct WorkspaceVisit {
        let page: LumaPage
        let scope: StorageScope
        let tool: String?
    }

    private var currentVisit: WorkspaceVisit {
        WorkspaceVisit(page: page, scope: storageScope, tool: page == .tools ? toolNavigation.route : nil)
    }

    private func go(_ next: LumaPage, scope: StorageScope = .all) {
        if page != next {
            backVisits.append(currentVisit)
            if backVisits.count > 40 { backVisits.removeFirst() }
            forwardVisits.removeAll()
        }
        display(WorkspaceVisit(page: next, scope: scope, tool: next == .tools ? toolNavigation.route : nil))
    }

    private func stepBack() {
        guard let destination = backVisits.popLast() else { return }
        forwardVisits.append(currentVisit)
        display(destination)
    }

    private func stepForward() {
        guard let destination = forwardVisits.popLast() else { return }
        backVisits.append(currentVisit)
        display(destination)
    }

    private func display(_ visit: WorkspaceVisit) {
        if visit.page == .tools, toolNavigation.route != visit.tool {
            if let tool = visit.tool { toolNavigation.open(tool) }
            else { toolNavigation.backToLibrary() }
        }
        if visit.page == .storage && storageScope != visit.scope {
            selected.removeAll()
            storageScope = visit.scope
        }
        guard visit.page != page else { return }
        let pages = LumaPage.mac + LumaPage.studio
        nextPageBelow = (pages.firstIndex(of: visit.page) ?? 0) > (pages.firstIndex(of: page) ?? 0)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.21)) { page = visit.page }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                LumaEmblem().frame(width: 33,height: 37)
                Text("Luma").font(.system(size: 27,weight: .semibold,design:.rounded)).tracking(-1.0)
                Text("栖光").font(.system(size: 12,weight: .medium)).foregroundStyle(LumaTheme.secondary).padding(.top, 4)
            }
            .padding(.leading, 18).padding(.top, 27).padding(.bottom, 20)
            ScrollView {
              VStack(alignment:.leading,spacing:2) {
                ForEach([LumaPage.mac,LumaPage.studio],id:\.self) { group in
                    Text(group == LumaPage.mac ? "我的 Mac" : "AI 工作区")
                        .font(.system(size:10,weight:.semibold)).foregroundStyle(LumaTheme.secondary)
                        .padding(.leading,13).padding(.top,12).padding(.bottom,4)
                    ForEach(group) { item in
                        sidebarButton(item)
                    }
                }
              }.padding(.horizontal, 12)
            }.scrollIndicators(.hidden)
            Spacer(minLength: 0)
            Rectangle().fill(LumaTheme.line).frame(height: 1).padding(.horizontal,16)
            HStack(spacing: 10) {
                Image(systemName:"laptopcomputer").font(.system(size:20)).foregroundStyle(LumaTheme.secondary)
                VStack(alignment:.leading,spacing:3) {
                    Text("此 Mac").font(.system(size:12,weight:.semibold))
                    Text("本地模式").font(.system(size:11)).foregroundStyle(LumaTheme.secondary)
                }
            }.padding(.horizontal,22).padding(.vertical,19)
        }
        .frame(maxHeight:.infinity)
        .background {
            LinearGradient(
                colors: [LumaTheme.lavender.opacity(0.09), Color.white.opacity(0.018), Color.black.opacity(0.11)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        }
    }

    private func sidebarButton(_ item: LumaPage) -> some View {
        let current = page == item
        return Button {
            if item == .tools && current { toolNavigation.backToLibrary() }
            go(item)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: item.icon)
                    .font(.system(size: 14, weight: current ? .semibold : .medium))
                    .foregroundStyle(current ? item.accent : LumaTheme.secondary)
                    .frame(width: 20)
                Text(item.label)
                    .font(.system(size: 13, weight: current ? .semibold : .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
                if current {
                    Text(item.shortcutLabel).font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(item.accent.opacity(0.8)).accessibilityHidden(true)
                }
            }
            .foregroundStyle(current ? LumaTheme.text : LumaTheme.secondary)
            .padding(.horizontal, 13).frame(height: 34)
            .background {
                if current {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LinearGradient(colors: [item.accent.opacity(0.22), item.accent.opacity(0.08)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(item.accent.opacity(0.17), lineWidth: 0.8)
                        }
                        .overlay(alignment: .leading) {
                            Capsule().fill(item.accent).frame(width: 3, height: 14)
                        }
                        .matchedGeometryEffect(id: "current-page", in: navigation)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceRowStyle())
        .keyboardShortcut(item.shortcut, modifiers: item.modifiers)
        .accessibilityIdentifier("workspace." + item.rawValue)
        .accessibilityAddTraits(current ? .isSelected : [])
        .help(item.label + "  " + item.shortcutLabel)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 1) {
                historyButton(back: true, destination: backVisits.last?.page, action: stepBack)
                historyButton(back: false, destination: forwardVisits.last?.page, action: stepForward)
            }
            .padding(2)
            .modifier(WorkspaceToolbarMaterial())
            if page == .tools, let tool = toolNavigation.tool {
                Button { toolNavigation.back() } label: {
                    HStack(spacing:4) {
                        Image(systemName:"chevron.backward").font(.system(size:11,weight:.semibold))
                        Text(toolNavigation.previous?.title ?? "工具箱")
                    }
                    .font(.system(size:13,weight:.medium))
                    .padding(.horizontal,10).frame(height:29)
                    .modifier(WorkspaceToolbarMaterial())
                }.buttonStyle(.plain).keyboardShortcut("[",modifiers:.command)
                    .accessibilityIdentifier("tool.back")
                    .accessibilityLabel("返回" + (toolNavigation.previous?.title ?? "工具箱"))
                Menu {
                    ForEach(MacTool.all.filter { $0.category == tool.category }) { item in
                        Button {
                            toolNavigation.follow(item.id)
                        } label: {
                            if item == tool { Label(item.title,systemImage:"checkmark") }
                            else { Text(item.title) }
                        }
                    }
                } label: {
                    Text(tool.category + "工具").font(.system(size:14,weight:.semibold))
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityIdentifier("tool.related")
                .accessibilityLabel(tool.category + "工具，当前" + tool.title)
                .help("切换" + tool.category + "工具")
            } else {
                Text(page == .overview ? "日常总览" : page == .agents ? "AI 工作区" : page.label)
                    .font(.system(size:24,weight:.bold)).tracking(-0.6)
            }
            if previewLedger != nil { Text("示例数据").foregroundStyle(LumaTheme.secondary).font(.caption) }
            Spacer()
            Button { searching = true } label: {
                HStack(spacing:8) {
                    Image(systemName:"magnifyingglass")
                    Text("搜索功能")
                    Text("⌘ K").font(.system(size:10,design:.monospaced))
                        .padding(.horizontal,4).padding(.vertical,2)
                        .background(.white.opacity(0.065),in:RoundedRectangle(cornerRadius:3))
                }
                .font(.caption).foregroundStyle(LumaTheme.secondary)
                .padding(.horizontal,9).frame(height:28)
                .modifier(WorkspaceToolbarMaterial())
            }.buttonStyle(WorkspaceRowStyle()).keyboardShortcut("k",modifiers:.command).padding(.trailing,12).accessibilityIdentifier("workspace.search")
            HStack(spacing:6) {
                Image(systemName:"calendar").font(.system(size:11))
                Text(Date.now.formatted(.dateTime.month().day().weekday().locale(Locale(identifier:"zh_CN"))))
                    .font(.system(size:12,weight:.medium))
            }.foregroundStyle(LumaTheme.secondary)
        }.padding(.horizontal,30).padding(.top,24).padding(.bottom,20)
    }

    private func historyButton(back: Bool, destination: LumaPage?, action: @escaping () -> Void) -> some View {
        let title = back ? "上个工作区" : "下个工作区"
        return Button(action: action) {
            Image(systemName: back ? "chevron.backward" : "chevron.forward")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(destination == nil ? LumaTheme.secondary.opacity(0.33) : LumaTheme.text)
                .frame(width: 23, height: 23)
                .contentShape(Rectangle())
        }
        .buttonStyle(WorkspaceRowStyle())
        .disabled(destination == nil)
        .keyboardShortcut(back ? .leftArrow : .rightArrow, modifiers: [.command, .option])
        .accessibilityLabel(title + (destination.map { "，" + $0.label } ?? ""))
        .accessibilityIdentifier(back ? "workspace.back" : "workspace.forward")
        .help(title + (destination.map { " · " + $0.label } ?? "") + (back ? "  ⌥⌘←" : "  ⌥⌘→"))
    }
}

private struct OverviewWorkspace: View {
    @ObservedObject var engine: MacEngine
    let ledger: UsageLedger
    let calendarFocus: Date?
    let calendarVisit: UUID
    let go: (LumaPage) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appeared = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            GeometryReader { geometry in
                HStack(spacing: 14) {
                    OverviewHero(engine: engine, results: { go(.storage) })
                    DiskPanel(disk: engine.disk)
                        .frame(width: min(270, max(191, geometry.size.width * 0.275)))
                }
            }
            .frame(height: 258)
            AgentUsageCalendarView(ledger: ledger, initialDate: calendarFocus) { go(.agents) }
                .id(calendarVisit)
                .id("overview.agent-calendar")
            StudioShortcuts { go($0) }
                .offset(y: reduceMotion || appeared ? 0 : 6)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: appeared)
            HStack(alignment: .top, spacing: 14) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("最近检查").font(.system(size: 15, weight: .semibold))
                    recentScan
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                MacQuickTools()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .offset(y: reduceMotion || appeared ? 0 : 9)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.31), value: appeared)
        }
        .onAppear { appeared = true }
        .task { await engine.loadRecentScan() }
    }

    private var recentScan: some View {
        Button {
            if engine.lastScan != nil {
                go(.storage)
            } else {
                NotificationCenter.default.post(name: .lumaOpenTool, object: "activity")
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: engine.recentScan == nil ? "clock" : "clock.badge.checkmark")
                    .font(.system(size: 19, weight: .medium))
                    .foregroundStyle(engine.recentScan == nil ? LumaTheme.secondary : LumaTheme.mint)
                    .frame(width: 36, height: 36)
                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
                VStack(alignment: .leading, spacing: 5) {
                    if let scan = engine.recentScan {
                        Text(lumaTime(scan.date)).font(.system(size: 14, weight: .semibold))
                        Text("\(scan.locations) 个位置 · \(scan.partial ? "至少 " : "")\(lumaBytes(scan.bytes))")
                            .monospacedDigit().font(.caption).foregroundStyle(LumaTheme.secondary)
                            .lineLimit(2)
                    } else {
                        Text(engine.recentScanReadFailed ? "暂时无法读取记录" : "尚无扫描记录")
                            .font(.system(size: 14, weight: .semibold))
                        Text(engine.recentScanReadFailed ? "打开整理活动查看详情。" : "完成空间扫描后，在这里回看。")
                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(LumaTheme.secondary)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            .modifier(OverviewUtilitySurface())
        }
        .buttonStyle(WorkspaceRowStyle())
        .accessibilityIdentifier("overview.recent")
        .help(engine.lastScan == nil ? "打开整理活动" : "查看此次扫描的占用明细")
    }
}
