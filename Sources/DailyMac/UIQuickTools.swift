import SwiftUI
import AppKit

enum StorageScope: Equatable {
    case all, agents, developer, product(String)

    var title: String {
        switch self {
        case .all: return "全部位置"
        case .agents: return "Agent 产物"
        case .developer: return "开发工具"
        case .product(let name): return name
        }
    }

    func includes(_ item: CacheItem) -> Bool {
        switch self {
        case .all: return true
        case .developer: return item.agentProduct == nil
        case .agents: return item.agentProduct != nil
        case .product(let name):
            guard let product = item.agentProduct else { return false }
            if name == "Codex" { return ["Codex", "Codex CLI", "Codex 桌面端"].contains(product) }
            return name == product
        }
    }
}

struct MacQuickTools: View {
    @State private var openError: String?

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            Text("常用工具").font(.system(size:17,weight:.semibold))
            HStack(spacing:12) {
                shortcut("活动监视器", icon:"waveform.path.ecg", tint:LumaTheme.mint) {
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else {
                        openError = "系统没有返回活动监视器的应用位置。"; return
                    }
                    NSWorkspace.shared.openApplication(at:url,configuration:.init()) { _, error in
                        if let error { DispatchQueue.main.async { openError = error.localizedDescription } }
                    }
                }
                shortcut("下载文件夹", icon:"arrow.down.to.line", tint:LumaTheme.lavender) {
                    guard let url = FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first,
                          FileManager.default.fileExists(atPath:url.path), NSWorkspace.shared.open(url) else {
                        openError = "无法打开当前用户的下载文件夹。"; return
                    }
                }
            }
        }
        .alert("未能打开工具",isPresented:Binding(get:{openError != nil},set:{if !$0 { openError=nil }})) {
            Button("好"){openError=nil}
        } message:{Text(openError ?? "")}
    }

    private func shortcut(_ text:String, icon:String, tint:Color, open:@escaping ()->Void) -> some View {
        Button(action:open) {
            HStack(spacing:9) {
                Image(systemName:icon).frame(width:20).foregroundStyle(tint)
                Text(text).font(.system(size:13,weight:.medium)); Spacer()
                Image(systemName:"arrow.up.right").font(.system(size:10,weight:.medium)).foregroundStyle(LumaTheme.secondary)
            }
            .padding(.horizontal,14).frame(height:40)
            .background(LumaTheme.panel,in:RoundedRectangle(cornerRadius:11,style:.continuous))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help("打开\(text)")
    }
}
