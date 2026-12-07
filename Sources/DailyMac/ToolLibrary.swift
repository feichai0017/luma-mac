import AppKit
import SwiftUI

private struct MacTool: Identifiable {
    let id: String
    let title: String
    let icon: String
    let category: String
    let detail: String
    init(_ id: String, _ title: String, _ icon: String, _ category: String, _ detail: String) {
        self.id = id; self.title = title; self.icon = icon; self.category = category; self.detail = detail
    }
}

struct ToolLibrary: View {
    @State private var query = ""
    @State private var category = "全部"
    @State private var errorText: String?
    @State private var localPage: String?
    @AppStorage("tools.favoriteRoutes") private var favoriteIDs = ""
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let categories = ["全部", "收藏", "存储", "应用", "维护", "开发"]
    private static let tools: [MacTool] = [
        .init("explorer","空间浏览器","chart.bar.xaxis","存储","按占用大小逐层查看文件夹"),
        .init("similar","相似照片","photo.on.rectangle.angled","存储","比较缩略图，保留喜欢的照片"),
        .init("cloud","云盘本地副本","icloud","存储","查看同步目录与本地下载状态"),
        .init("remote","远端云盘","externaldrive.connected.to.line.below","存储","通过已配置的 rclone 查看云端文件"),
        .init("browser","浏览器管理","macwindow","维护","管理 Chromium 标签页和浏览数据"),
        .init("malware","恶意软件检查","shield","维护","用本地 ClamAV 检查选定文件"),
        .init("inbox","收件箱整理","tray.full","维护","按发件人审阅订阅邮件"),
        .init("maintenance","磁盘与索引验证","checkmark.seal","维护","验证磁盘、索引与备份快照"),
        .init("screen","屏幕清洁模式","display","维护","显示纯黑屏幕，暂停常规键入"),
        .init("mail","邮件附件","envelope","存储","审阅下载到本机的邮件附件"),
        .init("orphans","应用残留","shippingbox","应用","查找已卸载应用留下的文件"),
        .init("apps","完整卸载","archivebox","应用","核对应用包与关联文件"),
        .init("vendor","原厂应用更新","arrow.triangle.2.circlepath","应用","核对受支持厂商的更新来源"),
        .init("updates","Homebrew 更新","arrow.down.circle","应用","检查 Homebrew 管理的应用更新"),
        .init("privacy","应用权限","hand.raised","应用","查看已安装应用声明的权限，在系统设置中管理授权"),
        .init("performance","性能与启动项","waveform.path.ecg","维护","查看进程、后台项目及本地快照"),
        .init("protection","系统防护状态","lock.shield","维护","查看 FileVault、SIP 和防火墙"),
        .init("settings","定期清理","calendar.badge.clock","维护","设置检查间隔和自动清理条件"),
        .init("apple","Apple 资源","desktopcomputer","存储","检查系统素材和本地设备备份"),
        .init("duplicates","重复文件","doc.on.doc","存储","核对内容完全相同的副本"),
        .init("large","大型与旧文件","doc.text.magnifyingglass","存储","按大小或时间审阅文件"),
        .init("ai","AI 应用缓存","sparkles","开发","检查本地模型工具的缓存和日志"),
        .init("dev","开发工具缓存","hammer","开发","审阅包管理和编译工具缓存"),
        .init("xcode","Xcode 与模拟器","wrench.and.screwdriver","开发","检查构建、归档与模拟器数据"),
        .init("docker","Docker 空间","shippingbox.fill","开发","查看容器、镜像和构建缓存"),
        .init("usercache","应用缓存","square.stack.3d.up","存储","按应用查看用户缓存"),
        .init("junk","系统清理","internaldrive","维护","检查日志、缓存及临时文件"),
        .init("trash","废纸篓审阅","trash","存储","检查卷上的废纸篓内容"),
        .init("overview","综合扫描","viewfinder","维护","运行工具箱的跨类别检查")
    ]
    private var favorites: Set<String> { Set(favoriteIDs.split(separator: ",").map(String.init)) }
    private var visible: [MacTool] {
        Self.tools.filter { tool in
            (category == "全部" || category == tool.category || (category == "收藏" && favorites.contains(tool.id)))
                && (query.isEmpty || (tool.title + tool.detail).localizedCaseInsensitiveContains(query))
        }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let localPage {
                Button { self.localPage = nil } label: { Label("全部工具", systemImage: "chevron.left") }.buttonStyle(.plain)
                switch localPage {
                case "cloud": CloudStorageView()
                case "remote": RemoteDriveView()
                case "vendor": VendorUpdatesView()
                case "privacy": AppPrivacyView()
                case "malware": MalwareCheckView()
                case "inbox": MailReviewView()
                case "screen": ScreenCleaningView()
                case "maintenance": MaintenanceDeskView()
                default: BrowserWorkbench()
                }
            } else {
                HStack {
                    Text("所有工具").font(.system(size: 21, weight: .semibold))
                    Spacer()
                    HStack { Image(systemName: "magnifyingglass"); TextField("搜索工具", text: $query).textFieldStyle(.plain) }
                        .padding(9).frame(width: 207).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 9))
                }
                HStack(spacing: 7) {
                    ForEach(categories, id: \.self) { item in
                        Button {
                            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) { category = item }
                        } label: {
                            Text(item).font(.system(size: 12, weight: .semibold)).padding(.horizontal, 12).padding(.vertical, 6)
                                .foregroundStyle(category == item ? LumaTheme.lavender : LumaTheme.secondary)
                                .background(category == item ? LumaTheme.lavender.opacity(0.13) : Color.clear, in: Capsule())
                        }.buttonStyle(.plain)
                    }
                }
                if visible.isEmpty {
                    ContentUnavailableView(category == "收藏" ? "还没有收藏的工具" : "没有匹配的工具", systemImage: category == "收藏" ? "star" : "magnifyingglass")
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300), spacing: 12)], spacing: 12) {
                        ForEach(visible) { tool in
                            HStack(spacing: 9) {
                                Button { open(tool) } label: {
                                    HStack(spacing: 13) {
                                        Image(systemName: tool.icon).font(.system(size: 18, weight: .medium)).frame(width: 37, height: 37)
                                            .foregroundStyle(tint(tool.category)).background(tint(tool.category).opacity(0.12), in: RoundedRectangle(cornerRadius: 11))
                                        VStack(alignment: .leading, spacing: 5) {
                                            Text(tool.title).font(.system(size: 14, weight: .semibold))
                                            Text(tool.detail).font(.system(size: 11)).foregroundStyle(LumaTheme.secondary).lineLimit(2)
                                        }
                                        Spacer(minLength: 0)
                                    }.contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Button {
                                    var updated = favorites
                                    if !updated.insert(tool.id).inserted { updated.remove(tool.id) }
                                    favoriteIDs = updated.sorted().joined(separator: ",")
                                } label: {
                                    Image(systemName: favorites.contains(tool.id) ? "star.fill" : "star").font(.caption)
                                        .foregroundStyle(favorites.contains(tool.id) ? LumaTheme.warm : LumaTheme.secondary)
                                }.buttonStyle(.plain).accessibilityLabel("收藏" + tool.title)
                            }.padding(14).frame(maxWidth: .infinity, minHeight: 74, alignment: .leading)
                                .background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 13))
                        }
                    }
                }
                Text("系统清理、空间分析等高级工具将在内置的 PureMac 3.4.0 窗口中打开。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
            }
        }
        .alert("未能打开工具", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
            Button("好") { errorText = nil }
        } message: { Text(errorText ?? "") }
    }

    private func tint(_ group: String) -> Color {
        switch group { case "应用": return LumaTheme.warm; case "维护": return LumaTheme.mint; default: return LumaTheme.lavender }
    }
    private func open(_ tool: MacTool) {
        if ["cloud", "malware", "browser", "inbox", "screen", "maintenance", "remote", "vendor", "privacy"].contains(tool.id) { localPage = tool.id; return }
        EmbeddedToolLauncher.open(tool.id) { _, error in
            if let error { DispatchQueue.main.async { errorText = error.localizedDescription } }
        }
    }
}
