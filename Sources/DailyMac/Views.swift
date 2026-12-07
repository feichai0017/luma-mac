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
        case .overview: return ("总览", "square.grid.2x2", "1", "首页 日常 Mac")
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
    @ObservedObject private var engine: MacEngine
    let previewLedger: UsageLedger?
    @StateObject private var toolNavigation: ToolLibraryNavigation
    @State private var page: LumaPage
    @State private var selected = Set<String>()
    @State private var showingPlan = false
    @State private var reviewItems: [CacheItem] = []
    @State private var storageScope: StorageScope = .all
    @State private var sourceDetails = false
    @State private var analyticsSection = 0
    @State private var artifactSection = 0
    @State private var searching = false
    @State private var nextPageBelow = true
    @Namespace private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(initialPage: LumaPage = .overview, engine: MacEngine, previewLedger: UsageLedger? = nil,
         toolNavigation: ToolLibraryNavigation? = nil) {
        _toolNavigation = StateObject(wrappedValue: toolNavigation ?? ToolLibraryNavigation())
        self.previewLedger = previewLedger
        self.engine = engine
        _page = State(initialValue: initialPage)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 192)
            Rectangle().fill(LumaTheme.line).frame(width: 1)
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
            .background(LumaTheme.base)
        }
        .environment(\.locale,Locale(identifier:"zh_CN"))
        .foregroundStyle(LumaTheme.text).preferredColorScheme(.dark).tint(LumaTheme.lavender)
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenPage)) { event in
            if let id = event.object as? String, let destination = LumaPage(rawValue: id) { go(destination) }
        }
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenUsage)) { _ in go(.agents) }
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenTool)) { notice in
            if let route = notice.object as? String, toolNavigation.open(route) { go(.tools) }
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
        .onChange(of: engine.lastScan) { _,_ in selected.removeAll() }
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
        ScrollView {
            Group {
                switch page {
                case .overview:
                    overview
                case .storage:
                    StorageView(engine: engine, selected: $selected, scope: $storageScope) {
                        reviewItems = engine.items.filter { selected.contains($0.id) }
                        showingPlan = true
                    }
                case .agents:
                    VStack(alignment:.leading,spacing:17) {
                        StudioHeader { go(.artifacts) }
                        Picker("分析维度",selection:$analyticsSection) {
                            Text("Token 与费用").tag(0); Text("工具调用").tag(1)
                        }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:300)
                        if analyticsSection == 0 { UsageAnalyticsView(ledger:previewLedger ?? .shared) } else { CallActivityView() }
                        DisclosureGroup("DeepSeek Harness 与各 Agent 的本机记录", isExpanded:$sourceDetails) {
                            if sourceDetails { AgentUsageView(engine: engine) { scope in go(.storage, scope:scope) } }
                        }.onChange(of:sourceDetails) { _,expanded in if expanded { engine.loadUsage() } }
                    }
                case .sessions: SessionLibraryView()
                case .accounts: AccountsHubView()
                case .artifacts:
                    VStack(alignment:.leading,spacing:16) {
                        Picker("盘点内容",selection:$artifactSection) {
                            Text("Agent 产物").tag(0); Text("本地模型").tag(1); Text("项目中间产物").tag(2)
                        }.pickerStyle(.segmented).frame(maxWidth:390)
                        if artifactSection == 0 { AgentArtifactsView() }
                        else if artifactSection == 1 { LocalModelsView() }
                        else { ProjectBuildReviewView() }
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

    private func go(_ next: LumaPage, scope: StorageScope = .all) {
        if next == .storage && storageScope != scope { selected.removeAll(); storageScope = scope }
        guard next != page else { return }
        let pages = LumaPage.mac + LumaPage.studio
        nextPageBelow = (pages.firstIndex(of: next) ?? 0) > (pages.firstIndex(of: page) ?? 0)
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.24)) { page = next }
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
            LinearGradient(colors:[LumaTheme.side,LumaTheme.side,LumaTheme.base],startPoint:.topLeading,endPoint:.bottomTrailing)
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
            .foregroundStyle(current ? item.accent : LumaTheme.secondary)
            .padding(.horizontal, 13).frame(height: 34)
            .background {
                if current {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(LinearGradient(colors: [item.accent.opacity(0.20), item.accent.opacity(0.065)],
                                             startPoint: .leading, endPoint: .trailing))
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
        HStack {
            if page == .tools, let tool = toolNavigation.tool {
                Button { toolNavigation.back() } label: {
                    HStack(spacing:4) {
                        Image(systemName:"chevron.backward").font(.system(size:11,weight:.semibold))
                        Text(toolNavigation.previous?.title ?? "工具箱")
                    }
                    .font(.system(size:13,weight:.medium))
                    .padding(.horizontal,10).frame(height:29)
                    .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:8))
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
                .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:8))
                .overlay { RoundedRectangle(cornerRadius:8).strokeBorder(LumaTheme.line,lineWidth:0.8) }
            }.buttonStyle(WorkspaceRowStyle()).keyboardShortcut("k",modifiers:.command).padding(.trailing,12).accessibilityIdentifier("workspace.search")
            HStack(spacing:6) {
                Image(systemName:"calendar").font(.system(size:11))
                Text(Date.now.formatted(.dateTime.month().day().weekday().locale(Locale(identifier:"zh_CN"))))
                    .font(.system(size:12,weight:.medium))
            }.foregroundStyle(LumaTheme.secondary)
        }.padding(.horizontal,30).padding(.top,24).padding(.bottom,20)
    }

    private var overview: some View {
        VStack(alignment:.leading,spacing:20) {
            GeometryReader { geometry in
                HStack(spacing: 14) {
                    OverviewHero(engine: engine, results: { go(.storage) })
                    DiskPanel(disk: engine.disk)
                        .frame(width: min(246, max(191, geometry.size.width * 0.275)))
                }
            }.frame(height: 245)
            StudioShortcuts { go($0) }
            VStack(alignment:.leading,spacing:12) {
                Text("最近检查").font(.system(size:17,weight:.semibold))
                Button { go(.storage) } label: {
                    HStack(spacing:13) {
                        Image(systemName:engine.lastScan == nil ? "clock" : "checkmark.circle")
                            .foregroundStyle(engine.lastScan == nil ? LumaTheme.secondary : LumaTheme.mint)
                            .frame(width:34,height:34).background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:10))
                        VStack(alignment:.leading,spacing:4) {
                            Text(engine.lastScan.map { "本次打开 · \(lumaTime($0))" } ?? "本次打开尚无检查记录")
                                .font(.system(size:13,weight:.medium))
                            Text(engine.lastScan == nil ? "完成扫描后，可在这里查看占用明细。" : "\(engine.items.count) 个缓存位置已检查")
                                .font(.system(size:11)).foregroundStyle(LumaTheme.secondary)
                        }
                        Spacer()
                        Image(systemName:"chevron.right").font(.system(size:11)).foregroundStyle(LumaTheme.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.padding(.horizontal,3)
            MacQuickTools().padding(.horizontal,3)
        }
    }
}

private struct OverviewHero: View {
    @ObservedObject var engine: MacEngine
    let results: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drift: CGFloat = 0
    private static let art: NSImage? = {
        guard let u = Bundle.main.url(forResource: "Art",withExtension:"png") ?? Bundle.module.url(forResource: "Art",withExtension:"png") else { return nil }
        return NSImage(contentsOf:u)
    }()
    private var total: Int64 { engine.items.reduce(0) { $0+$1.bytes } }
    var body: some View {
        GeometryReader { g in
            let w=g.size.width, h=g.size.height
            let artWidth = min(w * 0.72, h * 1.55)
            ZStack(alignment:.leading) {
                Color(red:0.137,green:0.111,blue:0.217)
                if let art = Self.art {
                    Image(nsImage:art).resizable().aspectRatio(contentMode:.fill)
                        .frame(width:artWidth,height:h,alignment:.center).clipped()
                        .mask(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.white,location:0.24),.init(color:.white,location:1)],startPoint:.leading,endPoint:.trailing))
                        .offset(x:w-artWidth + drift,y:0).accessibilityHidden(true)
                } else {
                    RadialGradient(colors:[.purple.opacity(0.64),.clear],center:.trailing,startRadius:16,endRadius:w*0.7)
                }
                let backdrop=Color(red:0.137,green:0.111,blue:0.217)
                LinearGradient(stops:[.init(color:backdrop,location:0),.init(color:backdrop,location:0.26),.init(color:backdrop.opacity(0.94),location:0.36),.init(color:backdrop.opacity(0.43),location:0.52),.init(color:backdrop.opacity(0.04),location:0.72),.init(color:.clear,location:1)],startPoint:.leading,endPoint:.trailing)
                if engine.isScanning && !reduceMotion {
                    ScanSweep().opacity(0.68).allowsHitTesting(false)
                }
                VStack(alignment:.leading,spacing:0) {
                    HStack(spacing:7) {
                        Circle().fill(engine.isScanning ? LumaTheme.lavender : engine.lastScan == nil ? LumaTheme.lavender : LumaTheme.mint).frame(width:6,height:6)
                        Text(engine.isScanning ? "扫描中" : engine.phase == "扫描已取消" ? "扫描已取消" : engine.lastScan == nil ? "准备就绪" : "已完成检查").font(.system(size:11,weight:.semibold))
                    }.foregroundStyle(Color.white.opacity(0.82))
                    Spacer(minLength:10)
                    Text(engine.isScanning ? "正在检查空间" : engine.lastScan == nil ? "检查本机空间" : "空间检查完成")
                        .font(.system(size:w < 500 ? 29 : 34,weight:.bold)).tracking(-1.6)
                        .lineLimit(1).minimumScaleFactor(0.86).foregroundStyle(.white)
                    Text(engine.isScanning ? engine.phase : engine.lastScan == nil ? "查看应用缓存与开发工具占用了多少磁盘空间。" : "\(engine.items.contains(where: \.partial) ? "至少 " : "")\(lumaBytes(total)) 缓存占用，展开查看每个位置。")
                        .font(.system(size:13)).foregroundStyle(Color.white.opacity(0.76))
                        .lineLimit(2).frame(height:36,alignment:.leading).padding(.top,4)
                    Spacer(minLength:10)
                    if engine.isScanning {
                        HStack(spacing:12) {
                            ProgressView(value: min(1,max(0,engine.progress))).progressViewStyle(.linear).frame(width:min(154,w*0.19))
                            Text(engine.progress,format:.percent.precision(.fractionLength(0))).monospacedDigit().font(.caption)
                            Button("取消") { engine.cancelScan() }.buttonStyle(.plain).font(.system(size:12,weight:.medium)).underline()
                        }.frame(height:38)
                    } else {
                        HStack(spacing:14) {
                            Button { if engine.lastScan == nil { engine.startScan() } else { results() } } label: {
                                Label(engine.lastScan == nil ? "开始扫描" : "查看明细",systemImage:engine.lastScan == nil ? "viewfinder" : "list.bullet")
                            }.buttonStyle(LumaButton(primary:true))
                            if engine.lastScan != nil {
                                Button("重新扫描") { engine.startScan() }.buttonStyle(.plain).font(.system(size:12)).foregroundStyle(LumaTheme.secondary)
                            }
                        }
                    }
                }.frame(width:min(w*0.49,370),alignment:.leading).padding(.leading,22).padding(.vertical,23)
            }
            .frame(width:w,height:h,alignment:.leading)
            .clipShape(RoundedRectangle(cornerRadius:21,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:21,style:.continuous).stroke(.white.opacity(0.125),lineWidth:0.8))
            .onContinuousHover { phase in
                guard !reduceMotion else { return }
                switch phase {
                case .active(let point): drift = (point.x/max(1,w)-0.5)*5
                case .ended: drift=0
                }
            }.animation(reduceMotion ? nil : .easeOut(duration:0.25),value:drift)
            .animation(reduceMotion ? nil : .easeInOut(duration:0.23),value:engine.isScanning)
        }
    }
}

private struct ScanSweep: View {
    @State private var began=Date()
    var body: some View {
        TimelineView(.animation(minimumInterval:1.0/24.0)) { t in
            GeometryReader { g in
                let cycle=t.date.timeIntervalSince(began).truncatingRemainder(dividingBy:2.6)/2.6
                LinearGradient(colors:[.clear,LumaTheme.lavender.opacity(0.18),.clear],startPoint:.leading,endPoint:.trailing)
                    .frame(width:g.size.width*0.22,height:g.size.height*1.4)
                    .rotationEffect(.degrees(15)).offset(x:g.size.width*(0.40+cycle*0.73),y:-g.size.height*0.20)
            }
        }.accessibilityHidden(true)
    }
}

struct DiskPanel: View {
    let disk: DiskSnapshot
    @State private var showsAvailable = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let capacity = max(0, disk.totalBytes)
        let free = min(capacity, max(0, disk.availableBytes))
        let bytes = showsAvailable ? free : capacity - free
        let fraction = capacity > 0 ? Double(bytes) / Double(capacity) : 0
        let tint = showsAvailable ? LumaTheme.mint : LumaTheme.lavender

        VStack(spacing: 9) {
            HStack {
                Label("本地磁盘", systemImage: "internaldrive").font(.system(size:14,weight:.semibold))
                    .help("当前用户主目录所在磁盘")
                Spacer()
                Text(capacity > 0 ? lumaBytes(capacity) : "—")
                    .font(.caption.monospacedDigit()).foregroundStyle(LumaTheme.secondary)
            }
            Spacer(minLength: 0)
            ZStack {
                Circle().stroke(.white.opacity(0.08), lineWidth: 7)
                Circle()
                    .trim(from: 0, to: fraction)
                    .stroke(AngularGradient(colors:[tint.opacity(0.52), tint, tint.opacity(0.52)],center:.center),
                            style:StrokeStyle(lineWidth:7,lineCap:.round))
                    .rotationEffect(.degrees(-90))
                Circle().strokeBorder(tint.opacity(0.12),style:StrokeStyle(lineWidth:2,dash:[1,5]))
                    .padding(6)
                Text(capacity > 0 ? fraction.formatted(.percent.precision(.fractionLength(0))) : "—")
                    .font(.system(size:22,weight:.semibold,design:.rounded)).monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText())
            }
            .frame(width:82,height:82)
            .accessibilityHidden(true)
            Text(capacity > 0 ? lumaBytes(bytes) : "容量未提供")
                .font(.system(size:24,weight:.semibold,design:.rounded)).monospacedDigit()
                .contentTransition(reduceMotion ? .identity : .numericText())
                .accessibilityIdentifier("overview.disk.value")
                .accessibilityLabel((showsAvailable ? "可用空间" : "已用空间") + (capacity > 0 ? lumaBytes(bytes) : "未提供"))
            Spacer(minLength: 0)
            Picker("磁盘容量视图", selection: $showsAvailable) {
                Text("可用空间").tag(true)
                Text("已用空间").tag(false)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .accessibilityIdentifier("overview.disk.mode")
        }
        .padding(16)
        .background {
            let card = RoundedRectangle(cornerRadius:19,style:.continuous)
            card.fill(LumaTheme.panel)
            card.fill(LinearGradient(colors:[tint.opacity(0.095), .clear, .clear],startPoint:.topTrailing,endPoint:.bottomLeading))
            card.strokeBorder(LumaTheme.line,lineWidth:1)
        }
        .animation(reduceMotion ? nil : .smooth(duration:0.3), value:showsAvailable)
    }
}
