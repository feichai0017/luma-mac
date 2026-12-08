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
            Text("常用工具").font(.system(size: 15, weight: .semibold))
            HStack(spacing: 8) {
                shortcut("活动监视器", icon:"waveform.path.ecg", tint:LumaTheme.mint) {
                    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.ActivityMonitor") else {
                        openError = "系统没有返回活动监视器的应用位置。"; return
                    }
                    NSWorkspace.shared.openApplication(at:url,configuration:.init()) { _, error in
                        if let error { DispatchQueue.main.async { openError = error.localizedDescription } }
                    }
                }
                shortcut("下载文件夹", icon:"arrow.down.circle", tint:LumaTheme.lavender) {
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
            HStack(spacing: 7) {
                Image(systemName: icon).font(.system(size: 15, weight: .medium)).foregroundStyle(tint)
                Text(text).font(.system(size: 12, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "arrow.up.right")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(LumaTheme.secondary)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 64)
            .modifier(OverviewUtilitySurface())
        }
        .buttonStyle(WorkspaceRowStyle())
        .help("打开\(text)")
    }
}

struct OverviewUtilitySurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)

    func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    shape.fill(LumaTheme.panel)
                } else {
                    shape.fill(.white.opacity(0.047))
                }
            }
            .overlay { shape.strokeBorder(.white.opacity(0.12), lineWidth: 0.7) }
            .contentShape(shape)
    }
}
