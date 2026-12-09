import AppKit
import PureMacKit
import SwiftUI

struct MacTool: Identifiable, Hashable {
    let id: String
    let title: String
    let icon: String
    let category: String
    let detail: String
    init(_ id: String, _ title: String, _ icon: String, _ category: String, _ detail: String) {
        self.id = id; self.title = title; self.icon = icon; self.category = category; self.detail = detail
    }
}

extension MacTool {
    static let all: [MacTool] = [
        .init("agent-review","维护建议","sparkle.magnifyingglass","开发","按 Agent 核对缓存占用、保留原因和本机模型解读"),
        .init("claude-science","Claude Science 研究工作区","flask","开发","选择研究模型、整理材料与独立会话"),
        .init("agent-runtime","Agent 运行监视器","waveform.path.ecg","开发","查看进程内存、响应耗时、首 Token 延迟与样本覆盖"),
        .init("archived-sessions","Codex 归档会话","archivebox","开发","核对归档记录，占用与日期，按选择移入废纸篓或放回"),
        .init("git-worktrees","Git 工作树","arrow.triangle.branch","开发","检查分支、未提交工作与依赖占用，复核可重建缓存"),
        .init("agent-setup","Agent 自动接入","slider.horizontal.3","开发","检测已登录账号、配置 MCP 与本地模型，启动开源 Agent"),
        .init("activity","整理活动","clock.arrow.circlepath","维护","查看空间扫描、Agent 清理和云盘回收记录"),
        .init("desktop-rollback","Claude Desktop 配置回滚","clock.arrow.circlepath","开发","创建本机恢复点，核对变更并还原 Desktop 配置"),
        .init("folder-space","文件夹空间构成","chart.pie","存储","按类型查看磁盘占用，定位各类最大的文件"),
        .init("explorer","空间浏览器","chart.bar.xaxis","存储","按占用大小逐层查看文件夹"),
        .init("duplicates","重复文件","doc.on.doc","存储","核对内容完全相同的副本"),
        .init("similar","相似照片","photo.on.rectangle.angled","存储","比较缩略图，保留喜欢的照片"),
        .init("cloud","云盘本地副本","icloud","存储","查看同步目录与本地下载状态"),
        .init("remote","远端云盘","externaldrive.connected.to.line.below","存储","回收与恢复云端文件，查找重复项"),
        .init("browser","浏览器管理","macwindow","维护","管理标签页与浏览记录"),
        .init("health","Mac 健康","heart.text.square","维护","查看电池、存储和应用响应告警"),
        .init("malware","恶意软件检查","shield","维护","扫描选定文件和检查系统防护"),
        .init("inbox","收件箱整理","tray.full","维护","按发件人审阅订阅邮件"),
        .init("broken-login","失效启动项","exclamationmark.triangle","维护","复核本人启动项的目标路径，整理已经失效的配置"),
        .init("maintenance","磁盘与索引验证","checkmark.seal","维护","检查磁盘、重建索引与精简本地快照"),
        .init("screen","屏幕清洁模式","display","维护","显示纯黑屏幕，暂停常规键入"),
        .init("mail","邮件附件","envelope","存储","审阅下载到本机的邮件附件"),
        .init("orphans","应用残留","shippingbox","应用","查找已卸载应用留下的文件"),
        .init("apps","完整卸载","archivebox","应用","核对应用包与关联文件"),
        .init("vendor","原厂应用更新","arrow.triangle.2.circlepath","应用","核对受支持厂商的更新来源"),
        .init("updates","Homebrew 更新","arrow.down.circle","应用","检查 Homebrew 管理的应用更新"),
        .init("privacy-review","隐私与文稿版本","doc.badge.clock","维护","检查旧版本、已知 Wi-Fi 与最近项目"),
        .init("privacy","应用权限","hand.raised","应用","查看已安装应用声明的权限，在系统设置中管理授权"),
        .init("performance","性能与启动项","waveform.path.ecg","维护","查看进程、后台项目及本地快照"),
        .init("protection","系统防护状态","lock.shield","维护","查看 FileVault、SIP 和防火墙"),
        .init("settings","工具箱设置","slider.horizontal.3","维护","调整语言、外观、定期扫描和自动清理条件"),
        .init("apple","Apple 资源","desktopcomputer","存储","检查系统素材和本地设备备份"),
        .init("large","大型与旧文件","doc.text.magnifyingglass","存储","按大小或时间审阅文件"),
        .init("ai","AI 应用缓存","sparkles","开发","检查本地模型工具的缓存和日志"),
        .init("brew","Homebrew 缓存","shippingbox","开发","查看已下载的软件包和缓存"),
        .init("node","Node 包缓存","cube.box","开发","审阅 npm、Yarn 和 pnpm 缓存"),
        .init("rust","Rust 构建缓存","hammer","开发","审阅 Rust 项目的 target 构建目录"),
        .init("nodemodules","Node 项目依赖","folder.badge.gearshape","开发","查找项目中的 node_modules"),
        .init("dev","开发工具缓存","hammer","开发","审阅包管理和编译工具缓存"),
        .init("xcode","Xcode 与模拟器","wrench.and.screwdriver","开发","检查构建、归档与模拟器数据"),
        .init("docker","Docker 空间","shippingbox.fill","开发","查看容器、镜像和构建缓存"),
        .init("usercache","应用缓存","square.stack.3d.up","存储","按应用查看用户缓存"),
        .init("junk","系统清理","internaldrive","维护","检查日志、缓存及临时文件"),
        .init("trash","废纸篓审阅","trash","存储","检查卷上的废纸篓内容"),
        .init("overview","综合扫描","viewfinder","维护","运行工具箱的跨类别检查")
    ]

    static func named(_ id: String) -> Self? { all.first { $0.id == id } }

    func matches(_ search: String) -> Bool {
        search.isEmpty || [title, detail, category, id].contains { $0.localizedStandardContains(search) }
    }

    var tint: Color {
        switch category {
        case "应用": return LumaTheme.warm
        case "维护": return LumaTheme.mint
        case "开发": return Color(red: 0.62, green: 0.79, blue: 1)
        default: return LumaTheme.lavender
        }
    }
}

extension Notification.Name {
    static let lumaOpenTool = Notification.Name("org.lumaworkbench.openTool")
}

@MainActor
final class ToolLibraryNavigation: ObservableObject {
    @Published private(set) var route: String?
    @Published private(set) var reviewLink: MaintenanceReviewLink?
    @Published private(set) var reviewVisit = UUID()
    @Published var query = ""
    @Published var category = "全部"
    private var history: [String] = []
    var previous: MacTool? { history.last.flatMap(MacTool.named) }
    var tool: MacTool? { route.flatMap(MacTool.named) }

    @discardableResult
    func open(_ id: String, review: MaintenanceReviewLink? = nil) -> Bool {
        guard MacTool.named(id) != nil else { return false }
        history.removeAll()
        reviewLink = review
        if id == "agent-review" { reviewVisit = UUID() }
        route = id
        return true
    }

    func follow(_ id: String) {
        guard id != route, MacTool.named(id) != nil else { return }
        reviewLink = nil
        if let route { history.append(route) }
        route = id
    }

    func back() { route = history.popLast() }
    func backToLibrary() { history.removeAll(); route = nil }
}

struct ToolLibrary: View {
    @ObservedObject var navigation: ToolLibraryNavigation
    @AppStorage("tools.favoriteRoutes") private var favoriteIDs = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var searchFocused: Bool
    @Namespace private var categoryTransition

    private let categories = ["全部", "收藏", "存储", "应用", "维护", "开发"]
    private var favorites: Set<String> { Set(favoriteIDs.split(separator: ",").map(String.init)) }
    private var filtered: [MacTool] {
        let query = navigation.query.trimmingCharacters(in:.whitespacesAndNewlines)
        return MacTool.all.filter { tool in
            (navigation.category == "全部" || navigation.category == tool.category ||
             (navigation.category == "收藏" && favorites.contains(tool.id))) && tool.matches(query)
        }
    }
    private var featured: MacTool? {
        guard navigation.category == "全部", navigation.query.isEmpty else { return nil }
        return MacTool.named("overview")
    }

    var body: some View {
        ZStack {
            directory
                .opacity(navigation.route == nil ? 1 : 0)
                .disabled(navigation.route != nil)
                .allowsHitTesting(navigation.route == nil)
                .accessibilityHidden(navigation.route != nil)
            if let tool = navigation.tool {
                destination(tool)
                    .id(tool.id)
                    .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .lumaGlassSurface(tint: tool.tint, radius: 18)
                    .padding(.horizontal,24).padding(.bottom,20)
                    .accessibilityElement(children:.contain)
                    .accessibilityIdentifier("tool.detail." + tool.id)
                    .transition(reduceMotion ? .identity : .asymmetric(
                        insertion: .opacity.combined(with: .offset(x: 12)),
                        removal: .opacity
                    ))
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .animation(reduceMotion ? nil : .smooth(duration:0.21), value:navigation.route)
        .onChange(of:navigation.route) { _,new in if new != nil { searchFocused = false } }
        .onKeyPress(keys:["f"]) { press in
            guard press.modifiers == .command, navigation.route == nil else { return .ignored }
            searchFocused = true
            return .handled
        }
    }

    private var directory: some View {
        VStack(spacing: 13) {
            filterBar
                .padding(.horizontal, 28)
                .frame(maxWidth: 1180)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let featured {
                        featuredCard(featured)
                    }
                    let tools = filtered.filter { $0.id != featured?.id }
                    if tools.isEmpty {
                        let emptyFavorites = navigation.category == "收藏" && navigation.query.isEmpty
                        ContentUnavailableView(emptyFavorites ? "还没有收藏的工具" : "没有匹配的工具",
                                               systemImage: emptyFavorites ? "star" : "magnifyingglass")
                            .frame(maxWidth: .infinity, minHeight: 170)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 274), spacing: 12)], spacing: 12) {
                            ForEach(tools) { tool in toolCard(tool) }
                        }
                    }
                }
                .padding(.horizontal, 28).padding(.top, 2).padding(.bottom, 24)
                .frame(maxWidth: 1180, alignment: .leading).frame(maxWidth: .infinity)
            }
            .accessibilityIdentifier("tool.catalog")
        }
    }

    private var filterBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 3) {
                ForEach(categories, id: \.self) { category in
                    let selected = navigation.category == category
                    Button {
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.21)) {
                            navigation.category = category
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if category == "收藏" {
                                Image(systemName: "star").font(.system(size: 10, weight: .semibold))
                                    .accessibilityHidden(true)
                            }
                            Text(category).font(.system(size: 12, weight: .semibold))
                        }
                        .foregroundStyle(selected ? LumaTheme.text : LumaTheme.secondary)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background {
                            if selected {
                                let tab = RoundedRectangle(cornerRadius: 8, style: .continuous)
                                tab.fill(LumaTheme.lavender.opacity(0.19))
                                    .overlay { tab.strokeBorder(LumaTheme.lavender.opacity(0.40), lineWidth: 0.75) }
                                    .matchedGeometryEffect(id: "tool.category.selected", in: categoryTransition)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceRowStyle())
                    .accessibilityIdentifier("tool.category." + category)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(3)
            .lumaGlassSurface(radius: 11)
            Spacer(minLength: 0)
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass").font(.caption)
                    .foregroundStyle(searchFocused ? LumaTheme.lavender : LumaTheme.secondary)
                TextField("搜索工具", text: $navigation.query)
                    .textFieldStyle(.plain).focused($searchFocused)
                    .accessibilityIdentifier("tool.search")
                    .onSubmit { if filtered.count == 1, let tool = filtered.first { open(tool) } }
                if !navigation.query.isEmpty {
                    Button {
                        navigation.query = ""
                        searchFocused = true
                    } label: {
                        Image(systemName: "xmark.circle.fill").font(.caption).foregroundStyle(LumaTheme.secondary)
                    }
                    .buttonStyle(LumaGlassPressStyle())
                    .accessibilityLabel("清空工具搜索")
                }
            }
            .padding(.horizontal, 10).frame(width: 154, height: 34)
            .lumaGlassSurface(radius: 11, highlighted: searchFocused)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: searchFocused)
        }
    }

    @ViewBuilder
    private func destination(_ tool: MacTool) -> some View {
        if PureMacToolSession.supports(tool.id) {
            PureMacToolView(route:tool.id) { id in navigation.follow(id) }
        } else {
            ScrollView {
                Group {
                    switch tool.id {
                    case "agent-review": MaintenanceReviewView(handoff: navigation.reviewLink).id(navigation.reviewVisit)
                    case "claude-science": ClaudeScienceWorkspaceView()
                    case "agent-runtime": AgentRuntimeView()
                    case "archived-sessions": ArchivedSessionsView()
                    case "git-worktrees": WorktreeAuditView()
                    case "agent-setup": AgentSetupView()
                    case "activity": MaintenanceActivityView(openTool: navigation.follow)
                    case "desktop-rollback": ClaudeDesktopRestoreView(initiallyExpanded: true)
                    case "folder-space": FolderSpaceView()
                    case "cloud": CloudStorageView()
                    case "remote": RemoteDriveView()
                    case "vendor": VendorUpdatesView()
                    case "health": SystemHealthView()
                    case "broken-login": BrokenLoginItemsView()
                    case "privacy-review": PrivacyReviewDeskView()
                    case "privacy": AppPrivacyView()
                    case "malware": MalwareCheckView()
                    case "inbox": MailReviewView()
                    case "screen": ScreenCleaningView()
                    case "maintenance": MaintenanceDeskView()
                    case "browser": BrowserWorkbench()
                    default: ContentUnavailableView("工具暂不可用",systemImage:"wrench.and.screwdriver")
                    }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(20)
            }
        }
    }

    private func open(_ tool: MacTool) {
        withAnimation(reduceMotion ? nil : .easeOut(duration:0.16)) { _ = navigation.open(tool.id) }
    }

    private func favorite(_ tool: MacTool) -> some View {
        let saved = favorites.contains(tool.id)
        return Button {
            var next = favorites
            if !next.insert(tool.id).inserted { next.remove(tool.id) }
            favoriteIDs = next.sorted().joined(separator:",")
        } label: {
            Image(systemName:saved ? "star.fill" : "star").font(.system(size:12,weight:.medium))
                .foregroundStyle(saved ? LumaTheme.warm : LumaTheme.secondary).frame(width:28,height:30)
                .symbolEffect(.bounce, options:.nonRepeating, value:reduceMotion ? false : saved)
                .contentShape(Rectangle())
        }.buttonStyle(WorkspaceRowStyle())
            .accessibilityIdentifier("tool.favorite." + tool.id)
            .accessibilityLabel((saved ? "取消收藏" : "收藏") + tool.title)
            .help(saved ? "取消收藏" : "收藏工具")
    }

    private func toolCard(_ tool: MacTool) -> some View {
        HStack(spacing:2) {
            Button { open(tool) } label: {
                HStack(spacing:12) {
                    ToolSymbol(icon:tool.icon,tint:tool.tint)
                    VStack(alignment:.leading,spacing:5) {
                        Text(tool.title).font(.system(size:14,weight:.semibold))
                        Text(tool.detail).font(.system(size:11)).foregroundStyle(LumaTheme.secondary).lineLimit(2)
                    }
                    Spacer(minLength:0)
                }.padding(.leading,13).padding(.vertical,12).frame(maxWidth:.infinity,minHeight:75,alignment:.leading)
                    .contentShape(Rectangle())
            }.buttonStyle(LumaGlassPressStyle()).accessibilityIdentifier("tool.open." + tool.id)
                .accessibilityLabel(tool.title).accessibilityHint(tool.detail)
            favorite(tool).padding(.trailing,6)
        }
        .modifier(ToolCardSurface(tint:tool.tint))
    }

    private func featuredCard(_ tool: MacTool) -> some View {
        ZStack(alignment: .leading) {
            ToolBannerArt()
            VStack(alignment: .leading, spacing: 8) {
                Text(tool.title).font(.system(size: 28, weight: .bold)).tracking(-0.8)
                Text("查看多个清理分类的扫描结果，再选择要整理的项目。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary)
                HStack(spacing: 8) {
                    Button { open(tool) } label: { Label("打开综合扫描", systemImage: "viewfinder") }
                        .buttonStyle(LumaButton(primary: true)).accessibilityIdentifier("tool.open.overview")
                    favorite(tool)
                }
                .padding(.top, 3)
            }
            .padding(.leading, 22)
        }
        .frame(height: 148)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .lumaGlassSurface(radius: 18)
    }
}

private struct ToolBannerArt: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    private static let artwork: NSImage? = {
        let url = Bundle.main.url(forResource: "Art", withExtension: "png")
            ?? Bundle.module.url(forResource: "Art", withExtension: "png")
        return url.flatMap(NSImage.init(contentsOf:))
    }()

    var body: some View {
        GeometryReader { geometry in
            if let art = Self.artwork {
                let size = geometry.size
                Image(nsImage: art).resizable().scaledToFill()
                    .frame(width: size.width * 0.51, height: size.height)
                    .scaleEffect(hovered && !reduceMotion ? 1.035 : 1, anchor: .center)
                    .clipped()
                    .mask(LinearGradient(colors: [.clear, .white, .white], startPoint: .leading, endPoint: .trailing))
                    .contentShape(Rectangle())
                    .onHover { hovered = $0 }
                    .animation(reduceMotion ? nil : .smooth(duration: 0.28), value: hovered)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct ToolCardSurface: ViewModifier {
    let tint: Color
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .lumaGlassSurface(tint: tint, radius: 14, highlighted: hovered)
            .offset(y: hovered && !reduceMotion ? -1.5 : 0)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : .smooth(duration: 0.19), value: hovered)
    }
}

private struct ToolSymbol: View {
    let icon:String
    let tint:Color
    var body:some View {
        Image(systemName:icon).font(.system(size:16,weight:.semibold))
            .symbolRenderingMode(.hierarchical).foregroundStyle(tint).frame(width:38,height:38)
            .background {
                let bezel = RoundedRectangle(cornerRadius:12,style:.continuous)
                bezel.fill(LinearGradient(colors:[tint.opacity(0.22),tint.opacity(0.055)],startPoint:.topLeading,endPoint:.bottomTrailing))
                bezel.strokeBorder(tint.opacity(0.18),lineWidth:0.65)
            }
            .accessibilityHidden(true)
    }
}
