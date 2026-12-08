import AppKit
import SwiftUI

extension Notification.Name {
    static let lumaOpenUsage = Notification.Name("org.lumaworkbench.openUsage")
    static let lumaOpenPage = Notification.Name("org.lumaworkbench.openPage")
}

struct StudioHeader: View {
    let openArtifacts: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    private static let artwork: NSImage? = {
        let url = Bundle.main.url(forResource:"AgentStudio",withExtension:"jpg") ?? Bundle.module.url(forResource:"AgentStudio",withExtension:"jpg")
        return url.flatMap(NSImage.init(contentsOf:))
    }()
    var body: some View {
        ZStack(alignment:.leading) {
            GeometryReader { g in
                ZStack {
                    Color(red:0.085,green:0.064,blue:0.107)
                    if let artwork = Self.artwork {
                        Image(nsImage:artwork).resizable().scaledToFit()
                            .frame(width:min(g.size.width,g.size.height*3),height:g.size.height)
                            .scaleEffect(hovered && !reduceMotion ? 1.015 : 1)
                            .mask(LinearGradient(stops:[.init(color:.clear,location:0),.init(color:.white,location:0.28)],startPoint:.leading,endPoint:.trailing))
                            .frame(maxWidth:.infinity,alignment:.trailing)
                    }
                }
            }.accessibilityHidden(true)
            VStack(alignment:.leading,spacing:8) {
                Text("Agent 工作台").font(.system(size:33,weight:.bold)).tracking(-1.1)
                Text("查看本机用量与工具调用").font(.callout).foregroundStyle(LumaTheme.secondary)
                Button(action:openArtifacts) {
                    HStack(spacing:7) { Text("检查 Agent 产物"); Image(systemName:"arrow.right") }
                        .font(.caption.weight(.medium)).padding(.horizontal,12).padding(.vertical,7)
                        .background(.white.opacity(0.09),in:Capsule())
                }.buttonStyle(.plain).padding(.top,3)
            }.padding(.leading,24)
        }.frame(height:135).clipShape(RoundedRectangle(cornerRadius:18))
        .overlay(RoundedRectangle(cornerRadius:18).strokeBorder(.white.opacity(0.12),lineWidth:0.7))
        .onHover { hovered = $0 }.animation(reduceMotion ? nil : .easeOut(duration:0.25),value:hovered)
    }
}

struct StudioShortcuts: View {
    let go: (LumaPage) -> Void
    @AppStorage("workspace.overview.shortcuts") private var stored = ""
    private let defaults: [LumaPage] = [.growth, .recovery, .projectCosts]
    private var choices: [LumaPage] { (LumaPage.mac + LumaPage.studio).filter { $0 != .overview } }

    private var pages: [LumaPage] {
        let saved = stored.split(separator: ",").compactMap { LumaPage(rawValue: String($0)) }
        guard saved.count == defaults.count, Set(saved).count == saved.count,
              saved.allSatisfy(choices.contains) else { return defaults }
        return saved
    }

    private func replace(_ old: LumaPage, with new: LumaPage) {
        var updated = pages
        guard let index = updated.firstIndex(of: old) else { return }
        if let other = updated.firstIndex(of: new) { updated.swapAt(index, other) }
        else { updated[index] = new }
        stored = updated.map(\.rawValue).joined(separator: ",")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("工作台快捷入口").font(.headline)
                Spacer()
                Menu {
                    ForEach(pages) { current in
                        Menu("替换「" + current.label + "」") {
                            ForEach(choices) { candidate in
                                Button { replace(current, with: candidate) } label: {
                                    if current == candidate { Label(candidate.label, systemImage: "checkmark") }
                                    else { Text(candidate.label) }
                                }
                            }
                        }
                    }
                    Divider()
                    Button("恢复默认入口") { stored = "" }.disabled(pages == defaults)
                } label: {
                    Label("编辑入口", systemImage: "slider.horizontal.3").font(.caption)
                }
                .menuStyle(.borderlessButton).fixedSize()
                .accessibilityIdentifier("overview.shortcuts.edit")
            }
            HStack(spacing: 12) {
                ForEach(pages) { page in
                    ProjectShortcut(page: page, open: go)
                }
            }
        }
    }
}

private struct ProjectShortcut: View {
    let page: LumaPage
    let open: (LumaPage) -> Void
    @State private var hover = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hint: String {
        switch page {
        case .growth: return "比较近 7 天与 30 天的占用"
        case .recovery: return "查看收据并放回文件"
        case .projectCosts: return "核对 AI 开销与预算"
        case .agents: return "查看 Token 与工具调用"
        case .sessions: return "搜索、导出或继续会话"
        case .accounts: return "查看额度与切换账号"
        case .artifacts: return "盘点缓存、模型与归档"
        case .connect: return "管理本地网关与客户端"
        case .storage: return "检查本机已知缓存"
        case .care: return "整理文件与管理应用"
        case .tools: return "使用 Mac 维护工具"
        case .overview: return ""
        }
    }

    var body: some View {
        let tint = page.accent
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
        Button { open(page) } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: page.icon)
                        .font(.system(size: 17, weight: .medium))
                        .symbolRenderingMode(.hierarchical).foregroundStyle(tint)
                        .frame(width: 33, height: 33)
                        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    Spacer()
                    Image(systemName: "arrow.up.right").font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(tint.opacity(hover ? 1 : 0.7))
                        .offset(x: hover && !reduceMotion ? 2 : 0, y: hover && !reduceMotion ? -2 : 0)
                }.padding(.bottom, 8)
                Text(page.label).font(.system(size: 16, weight: .semibold))
                Text(hint).font(.caption).foregroundStyle(LumaTheme.secondary)
            }
            .padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background {
                shape.fill(LumaTheme.panel)
                shape.fill(LinearGradient(colors: [tint.opacity(0.06), tint.opacity(0.15)],
                                          startPoint: .bottomLeading, endPoint: .topTrailing))
                GeometryReader { bounds in
                    Image(systemName: page.icon)
                        .font(.system(size: 93, weight: .ultraLight))
                        .foregroundStyle(tint.opacity(hover ? 0.24 : 0.13))
                        .rotationEffect(.degrees(hover && !reduceMotion ? -9 : -15))
                        .position(x: bounds.size.width - 24, y: 43)
                }
                .clipShape(shape).accessibilityHidden(true)
            }
            .overlay(shape.strokeBorder(tint.opacity(hover ? 0.63 : 0.24), lineWidth: 0.8))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .offset(y: hover && !reduceMotion ? -2 : 0)
        .onHover { hover = $0 }
        .animation(reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.12), value: hover)
        .accessibilityIdentifier("overview.shortcut." + page.rawValue)
    }
}

enum WorkspaceDestination: Identifiable {
    case page(LumaPage)
    case tool(MacTool)

    var id: String {
        switch self {
        case .page(let page): return "page." + page.rawValue
        case .tool(let tool): return "tool." + tool.id
        }
    }
    var label: String {
        switch self {
        case .page(let page): return page.label
        case .tool(let tool): return tool.title
        }
    }
    var symbol: String {
        switch self {
        case .page(let page): return page.icon
        case .tool(let tool): return tool.icon
        }
    }
    var context: String {
        switch self {
        case .page(let page): return page.shortcutLabel
        case .tool(let tool): return "工具箱 · " + tool.category
        }
    }
}

struct WorkspaceSearch: View {
    let select: (WorkspaceDestination) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var text = ""
    @State private var index = 0
    private var matches: [WorkspaceDestination] {
        let query = text.trimmingCharacters(in:.whitespacesAndNewlines)
        let pages = (LumaPage.mac + LumaPage.studio).filter {
            query.isEmpty || ($0.label + " " + $0.item.3).localizedStandardContains(query)
        }.map(WorkspaceDestination.page)
        guard !query.isEmpty else { return pages }
        let tools = MacTool.all.filter { $0.matches(query) }
        return tools.filter { $0.title == query || $0.id == query }.map(WorkspaceDestination.tool) +
            pages + tools.filter { $0.title != query && $0.id != query }.map(WorkspaceDestination.tool)
    }

    var body: some View {
        let results = matches
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Image(systemName:"magnifyingglass").font(.title3.weight(.medium))
                    .foregroundStyle(LumaTheme.lavender)
                TextField("搜索功能、工具或关键词",text:$text)
                    .textFieldStyle(.plain).font(.title3).focused($focused)
                    .accessibilityIdentifier("workspace.search.field")
                    .onSubmit { if results.indices.contains(index) { select(results[index]) } }
                Button { dismiss() } label: {
                    Text("esc").font(.system(size:11,design:.monospaced))
                        .foregroundStyle(LumaTheme.secondary)
                        .padding(.horizontal,6).padding(.vertical,3)
                        .overlay { RoundedRectangle(cornerRadius:4).strokeBorder(LumaTheme.line) }
                }.buttonStyle(WorkspaceRowStyle()).keyboardShortcut(.cancelAction)
                    .accessibilityLabel("关闭搜索")
            }.padding(.horizontal,20).frame(height:64)
            Divider()
            if results.isEmpty {
                ContentUnavailableView("没有匹配的功能",systemImage:"magnifyingglass",
                                       description:Text("试试工具名称，例如「重复文件」。"))
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:3) {
                            ForEach(Array(results.enumerated()),id:\.element.id) { offset,destination in
                                Button { select(destination) } label: {
                                    HStack(spacing:12) {
                                        Image(systemName:destination.symbol).font(.system(size:14,weight:.medium))
                                            .foregroundStyle(index == offset ? LumaTheme.lavender : LumaTheme.secondary)
                                            .frame(width:30,height:29)
                                            .background(.white.opacity(0.045),in:RoundedRectangle(cornerRadius:7))
                                        Text(destination.label).font(.system(size:14,weight:.medium))
                                        Spacer()
                                        Text(destination.context).font(.caption).foregroundStyle(LumaTheme.secondary)
                                    }
                                    .padding(.horizontal,9).frame(height:40)
                                    .background {
                                        if index == offset {
                                            RoundedRectangle(cornerRadius:9).fill(LumaTheme.lavender.opacity(0.13))
                                        }
                                    }
                                }
                                .buttonStyle(WorkspaceRowStyle())
                                .accessibilityIdentifier("workspace.search."+destination.id)
                                .accessibilityAddTraits(index == offset ? .isSelected : [])
                                .id(destination.id)
                            }
                        }.padding(.horizontal,12).padding(.vertical,9)
                    }
                    .onChange(of:index) { _,current in
                        guard results.indices.contains(current) else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration:0.12)) { proxy.scrollTo(results[current].id) }
                    }
                    .onChange(of:text) { _,_ in
                        if let first = results.first { proxy.scrollTo(first.id,anchor:.top) }
                    }
                }
            }
            Divider()
            HStack(spacing:14) {
                Label("选择",systemImage:"arrow.up.and.down")
                Label("打开",systemImage:"return")
                Spacer()
                Text("\(results.count) 个结果").monospacedDigit()
            }
            .font(.caption).foregroundStyle(LumaTheme.secondary)
            .padding(.horizontal,20).frame(height:33)
            .accessibilityHidden(true)
        }
        .frame(width:472,height:450)
        .background(LumaTheme.base)
        .onAppear { focused = true }
        .onChange(of:text) { _,_ in index = 0 }
        .onKeyPress(.downArrow) { index = min(index+1,max(0,results.count-1)); return .handled }
        .onKeyPress(.upArrow) { index = max(index-1,0); return .handled }
    }
}
