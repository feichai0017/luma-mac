import AppKit
import SwiftUI

extension Notification.Name { static let lumaOpenUsage = Notification.Name("org.lumaworkbench.openUsage") }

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
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("AI 工作区").font(.headline)
            HStack(spacing:10) {
                shortcut(.agents,"Token 与费用",LumaTheme.lavender)
                shortcut(.artifacts,"缓存与中间文件",LumaTheme.mint)
                shortcut(.accounts,"余额与限额",LumaTheme.warm)
            }
        }
    }
    private func shortcut(_ page:LumaPage,_ hint:String,_ color:Color) -> some View {
        Button { go(page) } label: {
            HStack(spacing:10) {
                Image(systemName:page.icon).font(.system(size:16,weight:.medium))
                    .foregroundStyle(color).frame(width:35,height:35)
                    .background(color.opacity(0.11),in:RoundedRectangle(cornerRadius:10))
                VStack(alignment:.leading,spacing:4) {
                    Text(page.label).font(.system(size:14,weight:.semibold))
                    Text(hint).font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                Spacer(minLength:0)
                Image(systemName:"arrow.up.right").font(.caption2.weight(.medium)).foregroundStyle(color.opacity(0.8))
            }
            .padding(12).frame(maxWidth:.infinity)
            .background {
                let shape = RoundedRectangle(cornerRadius:13,style:.continuous)
                shape.fill(LumaTheme.panel)
                shape.fill(LinearGradient(colors:[color.opacity(0.07),.clear],
                                          startPoint:.topLeading,endPoint:.bottomTrailing))
                shape.strokeBorder(LumaTheme.line,lineWidth:0.8)
            }
        }.buttonStyle(WorkspaceRowStyle())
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
        case .page(let page): return "⌘ " + String(page.shortcut.character)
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
