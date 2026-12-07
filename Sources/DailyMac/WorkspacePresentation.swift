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
                Label("本机 Agent",systemImage:"terminal").font(.caption.weight(.medium)).foregroundStyle(LumaTheme.mint)
                Text("开发者工作台").font(.system(size:32,weight:.bold)).tracking(-1.2)
                Button(action:openArtifacts) {
                    HStack(spacing:7) { Text("检查 Agent 产物"); Image(systemName:"arrow.right") }
                        .font(.caption.weight(.medium)).padding(.horizontal,12).padding(.vertical,7)
                        .background(.white.opacity(0.09),in:Capsule())
                }.buttonStyle(.plain).padding(.top,3)
            }.padding(.leading,24)
        }.frame(height:153).clipShape(RoundedRectangle(cornerRadius:18))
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
                Image(systemName:page.icon).foregroundStyle(color).frame(width:30,height:32)
                    .background(color.opacity(0.10),in:RoundedRectangle(cornerRadius:8))
                VStack(alignment:.leading,spacing:3) { Text(page.label).font(.subheadline.bold()); Text(hint).font(.caption).foregroundStyle(LumaTheme.secondary) }
                Spacer(minLength:0)
                Image(systemName:"chevron.right").font(.caption2).foregroundStyle(LumaTheme.secondary)
            }.padding(11).frame(maxWidth:.infinity).background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:12))
        }.buttonStyle(.plain)
    }
}

struct WorkspaceSearch: View {
    let select: (LumaPage) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var text = ""
    @State private var index = 0
    private var matches: [LumaPage] { (LumaPage.mac + LumaPage.studio).filter { text.isEmpty || ($0.label + " " + $0.item.3).localizedCaseInsensitiveContains(text) } }
    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(LumaTheme.lavender)
                TextField("搜索功能、产品或关键词",text:$text).textFieldStyle(.plain).font(.title3).focused($focused)
                    .onSubmit { if matches.indices.contains(index) { select(matches[index]) } }
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(.bottom,6)
            Divider()
            if matches.isEmpty { Text("没有匹配的功能").foregroundStyle(.secondary).padding(.vertical) }
            ForEach(Array(matches.enumerated()),id:\.element.id) { offset,page in
                Button { select(page) } label: {
                    HStack { Image(systemName:page.icon).frame(width:25); Text(page.label); Spacer(); Text("⌘ " + String(page.shortcut.character)).font(.caption.monospaced()).foregroundStyle(.secondary) }
                        .padding(.horizontal,10).frame(height:31)
                        .background(index == offset ? LumaTheme.lavender.opacity(0.14) : .clear,in:RoundedRectangle(cornerRadius:7))
                }.buttonStyle(.plain)
            }
            Spacer(minLength:0)
        }.padding(18).frame(width:445,height:445).onAppear { focused = true }
        .onChange(of:text) { _,_ in index = 0 }
        .onKeyPress(.downArrow) { index = min(index+1,max(0,matches.count-1)); return .handled }
        .onKeyPress(.upArrow) { index = max(index-1,0); return .handled }
    }
}
