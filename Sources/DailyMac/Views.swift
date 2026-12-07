import SwiftUI
import AppKit

enum LumaPage: String, CaseIterable, Identifiable {
    case overview, storage, agents, care, tools, sessions, accounts, artifacts, connect
    static let mac: [Self] = [.overview, .storage, .care, .tools]
    static let studio: [Self] = [.agents, .sessions, .artifacts, .accounts, .connect]
    var id: Self { self }
    var item: (String, String, KeyEquivalent, String) {
        switch self {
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

}

enum LumaTheme {
    static let base = Color(red: 0.082, green: 0.077, blue: 0.111)
    static let side = Color(red: 0.099, green: 0.092, blue: 0.133)
    static let panel = Color(red: 0.125, green: 0.119, blue: 0.164)
    static let line = Color.white.opacity(0.087)
    static let text = Color(red: 0.96, green: 0.946, blue: 0.989)
    static let secondary = Color(red: 0.725, green: 0.704, blue: 0.782)
    static let lavender = Color(red: 0.796, green: 0.715, blue: 1.0)
    static let mint = Color(red: 0.567, green: 0.86, blue: 0.747)
    static let warm = Color(red: 0.96, green: 0.772, blue: 0.61)
}

func lumaBytes(_ bytes: Int64) -> String {
    let value = Double(max(0, bytes))
    if value >= 1_000_000_000_000 { return String(format: "%.2f TB", value / 1e12) }
    if value >= 1_000_000_000 { return String(format: "%.1f GB", value / 1e9) }
    if value >= 1_000_000 { return String(format: "%.1f MB", value / 1e6) }
    if value >= 1_000 { return String(format: "%.0f KB", value / 1e3) }
    return "\(bytes) B"
}

func lumaTime(_ date: Date) -> String { date.formatted(.dateTime.month().day().hour().minute().locale(Locale(identifier: "zh_CN"))) }

struct LumaButton: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        LumaButtonSurface(label: configuration.label, primary: primary, pressed: configuration.isPressed)
    }
    private struct LumaButtonSurface<Label: View>: View {
        let label: Label
        let primary: Bool
        let pressed: Bool
        @State private var hovered = false
        @Environment(\.isEnabled) private var enabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        var body: some View {
            label.font(.system(size: 13, weight: .semibold))
                .foregroundStyle(primary ? Color(red: 0.14, green: 0.084, blue: 0.24) : LumaTheme.text)
                .padding(.horizontal, 18).frame(height: 38)
                .background {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(primary ? AnyShapeStyle(LinearGradient(colors: [Color(red: 0.934, green: 0.872, blue: 1), LumaTheme.lavender], startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Color.white.opacity(hovered ? 0.105 : 0.065)))
                }
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(primary ? 0.32 : 0.13), lineWidth: 0.7))
                .brightness(enabled && hovered ? 0.04 : 0)
                .opacity(enabled ? 1 : 0.44)
                .scaleEffect(reduceMotion || !enabled ? 1 : pressed ? 0.976 : hovered ? 1.018 : 1)
                .onHover { hovered = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: hovered)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: pressed)
        }
    }
}

struct LumaEmblem: View {
    var body: some View {
        Canvas { c, s in
            let unit = min(s.width, s.height)
            c.translateBy(x: s.width/2, y: s.height/2)
            c.rotate(by: .degrees(-14))
            var shape = Path()
            shape.move(to: .init(x: 0, y: -unit * 0.48))
            shape.addQuadCurve(to: .init(x: unit * 0.12, y: -unit * 0.1), control: .init(x: unit * 0.066, y: -unit * 0.19))
            shape.addQuadCurve(to: .init(x: unit * 0.45, y: 0), control: .init(x: unit * 0.24, y: -unit * 0.025))
            shape.addQuadCurve(to: .init(x: unit * 0.10, y: unit * 0.12), control: .init(x: unit * 0.18, y: unit * 0.05))
            shape.addQuadCurve(to: .init(x: 0, y: unit * 0.49), control: .init(x: unit * 0.04, y: unit * 0.24))
            shape.addQuadCurve(to: .init(x: -unit * 0.12, y: unit * 0.10), control: .init(x: -unit * 0.05, y: unit * 0.2))
            shape.addQuadCurve(to: .init(x: -unit * 0.45, y: 0), control: .init(x: -unit * 0.25, y: unit * 0.034))
            shape.addQuadCurve(to: .init(x: -unit * 0.1, y: -unit * 0.13), control: .init(x: -unit * 0.18, y: -unit * 0.044))
            shape.addQuadCurve(to: .init(x: 0, y: -unit * 0.48), control: .init(x: -unit * 0.031, y: -unit * 0.25))
            shape.closeSubpath()
            c.fill(shape, with: .linearGradient(.init(colors: [.white,LumaTheme.lavender, .purple]), startPoint: .init(x: -unit/3, y: -unit/3), endPoint: .init(x: unit/3, y: unit/2)))
        }.accessibilityHidden(true)
    }
}

struct RootView: View {
    @ObservedObject private var engine: MacEngine
    let previewLedger: UsageLedger?
    @State private var page: LumaPage
    @State private var selected = Set<String>()
    @State private var showingPlan = false
    @State private var reviewItems: [CacheItem] = []
    @State private var storageScope: StorageScope = .all
    @State private var sourceDetails = false
    @State private var analyticsSection = 0
    @State private var artifactSection = 0
    @State private var searching = false
    @Namespace private var navigation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    init(initialPage: LumaPage = .overview, engine: MacEngine, previewLedger: UsageLedger? = nil) {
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
                        case .tools: ToolLibrary()
                        }
                    }
                    .id(page)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 5)))
                    .frame(maxWidth: 1120, alignment: .leading)
                    .padding(.horizontal, 30).padding(.top, 4).padding(.bottom, 25)
                    .frame(maxWidth: .infinity, alignment: .center)
                }
                .scrollIndicators(.automatic)
            }
            .frame(maxWidth: .infinity,maxHeight: .infinity)
            .background(LumaTheme.base)
        }
        .environment(\.locale,Locale(identifier:"zh_CN"))
        .foregroundStyle(LumaTheme.text).preferredColorScheme(.dark).tint(LumaTheme.lavender)
        .onReceive(NotificationCenter.default.publisher(for:.lumaOpenUsage)) { _ in go(.agents) }
        .sheet(isPresented:$searching) { WorkspaceSearch { next in searching = false; go(next) } }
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

    private func go(_ next: LumaPage, scope: StorageScope = .all) {
        if next == .storage && storageScope != scope { selected.removeAll(); storageScope = scope }
        guard next != page else { return }
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) { page = next }

    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                LumaEmblem().frame(width: 33,height: 37)
                Text("Luma").font(.system(size: 27,weight: .semibold,design:.rounded)).tracking(-1.0)
                Text("栖光").font(.system(size: 12,weight: .medium)).foregroundStyle(LumaTheme.secondary).padding(.top, 4)
            }
            .padding(.leading, 18).padding(.top, 27).padding(.bottom, 20)
            VStack(alignment:.leading,spacing:2) {
                ForEach([LumaPage.mac,LumaPage.studio],id:\.self) { group in
                    Text(group == LumaPage.mac ? "我的 Mac" : "AI 工作区")
                        .font(.system(size:10,weight:.semibold)).foregroundStyle(LumaTheme.secondary)
                        .padding(.leading,13).padding(.top,12).padding(.bottom,4)
                    ForEach(group) { item in
                    Button { go(item) } label: {
                        HStack(spacing: 8) {
                            Image(systemName: item.icon).font(.system(size: 15,weight: page==item ? .semibold : .regular)).frame(width: 19)
                            Text(item.label).font(.system(size: 14,weight: page==item ? .semibold : .medium)).lineLimit(1).fixedSize(horizontal:true,vertical:false)
                            Spacer(minLength: 0)
                            if page == item { Circle().fill(LumaTheme.lavender).frame(width:5,height:5) }
                        }
                        .foregroundStyle(page==item ? LumaTheme.lavender : LumaTheme.secondary)
                        .padding(.horizontal, 13).frame(height: 33)
                        .background {
                            if page == item {
                                RoundedRectangle(cornerRadius:11,style:.continuous).fill(LumaTheme.lavender.opacity(0.115))
                                    .matchedGeometryEffect(id:"current-page",in:navigation)
                            }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).keyboardShortcut(item.shortcut, modifiers: .command)
                        .accessibilityAddTraits(page==item ? .isSelected : [])
                    }
                }
            }.padding(.horizontal, 12)
            Spacer()
            Rectangle().fill(LumaTheme.line).frame(height: 1).padding(.horizontal,16)
            HStack(spacing: 10) {
                Image(systemName:"laptopcomputer").font(.system(size:20)).foregroundStyle(LumaTheme.secondary)
                VStack(alignment:.leading,spacing:3) {
                    Text("此 Mac").font(.system(size:12,weight:.semibold))
                    Text("本地模式").font(.system(size:11)).foregroundStyle(LumaTheme.secondary)
                }
            }.padding(.horizontal,22).padding(.vertical,19)
        }.frame(maxHeight:.infinity).background(LumaTheme.side)
    }

    private var topBar: some View {
        HStack {
            Text(page == .overview ? "日常总览" : page == .agents ? "AI 工作区" : page.label).font(.system(size:24,weight:.bold)).tracking(-0.6)
            if previewLedger != nil { Text("示例数据").foregroundStyle(LumaTheme.secondary).font(.caption) }
            Spacer()
            Button { searching = true } label: {
                HStack(spacing:8) { Image(systemName:"magnifyingglass"); Text("搜索功能"); Text("⌘ K").font(.caption.monospaced()) }
                    .font(.caption).padding(.horizontal,10).frame(height:26)
                    .background(.white.opacity(0.055),in:RoundedRectangle(cornerRadius:7))
            }.buttonStyle(.plain).keyboardShortcut("k",modifiers:.command).padding(.trailing,12)
            HStack(spacing:6) {
                Image(systemName:"calendar").font(.system(size:11))
                Text(Date.now.formatted(.dateTime.month().day().weekday().locale(Locale(identifier:"zh_CN"))))
                    .font(.system(size:12,weight:.medium))
            }.foregroundStyle(LumaTheme.secondary)
        }.padding(.horizontal,30).padding(.top,24).padding(.bottom,20)
    }

    private var overview: some View {
        VStack(alignment:.leading,spacing:20) {
            OverviewHero(engine:engine,results:{go(.storage)})
            DiskPanel(disk:engine.disk)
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
            let artWidth = min(w * 0.72, h * 2.1)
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
                        .font(.system(size:w < 760 ? 34 : 39,weight:.bold)).tracking(-1.6)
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
                }.frame(width:min(w*0.49,475),alignment:.leading).padding(.leading,28).padding(.vertical,24)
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
        }.frame(height:251)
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
    var body: some View {
        let total=max(0,disk.totalBytes), free=max(0,min(total,disk.availableBytes)), used=total-free
        let fraction=total>0 ? Double(used)/Double(total) : 0
        VStack(alignment:.leading,spacing:13) {
            HStack(alignment:.center) {
                Label("本地磁盘",systemImage:"internaldrive").font(.system(size:15,weight:.semibold)).help("当前用户主目录所在磁盘")
                Spacer()
                Text(total > 0 ? "\(lumaBytes(total)) 容量" : "容量未提供").font(.system(size:12)).foregroundStyle(LumaTheme.secondary)
            }
            HStack(alignment:.firstTextBaseline,spacing:6) {
                Text(total > 0 ? lumaBytes(free) : "—").font(.system(size:30,weight:.semibold,design:.rounded)).tracking(-1).monospacedDigit()
                Text("可用").font(.system(size:13,weight:.medium)).foregroundStyle(LumaTheme.secondary)
                Spacer()
                Text(total > 0 ? "\(Int((fraction*100).rounded()))% 已用" : "用量未提供").font(.system(size:12,weight:.medium)).foregroundStyle(LumaTheme.secondary)
            }
            GeometryReader { g in
                ZStack(alignment:.leading) {
                    Capsule().fill(Color.white.opacity(0.09))
                    Capsule().fill(LinearGradient(colors:[Color(red:0.43,green:0.42,blue:0.80),LumaTheme.lavender],startPoint:.leading,endPoint:.trailing))
                        .frame(width:max(0,g.size.width*fraction))
                }
            }.frame(height:7).accessibilityHidden(true)
        }.padding(.horizontal,20).padding(.vertical,17)
            .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:16,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:16,style:.continuous).strokeBorder(LumaTheme.line,lineWidth:0.7))
    }
}
