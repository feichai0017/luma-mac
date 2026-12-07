import AppKit
import SwiftUI

struct PrivacyReviewDeskView: View {
    private enum Choice: Identifiable {
        case version(DeskDocumentVersions.Revision)
        case network(Data, DeskWiFi.Snapshot)
        case history
        var id: String {
            switch self {
            case .version(let entry): return entry.id.uuidString
            case .network(let value, _): return value.base64EncodedString()
            case .history: return "history"
            }
        }
        var title: String {
            switch self {
            case .version: return "永久移除这个旧版本？"
            case .network: return "忘记这个 Wi-Fi 网络？"
            case .history: return "清空栖光的最近文档记录？"
            }
        }
        var explanation: String {
            switch self {
            case .version(let record):
                let date = record.version.modificationDate.map(lumaTime) ?? "日期未知"
                return record.document.lastPathComponent + " · " + date + "。此版本会从 macOS 版本历史中永久移除。"
            case .network(let bytes, _):
                return (DeskWiFi.safeName(bytes) ?? "") + "。下次连接可能需要重新输入密码。使用 iCloud 钥匙串的设备也可能同步忘记这个网络。"
            case .history: return "清除栖光在系统中登记的最近文档列表，文件保留在原位置。"
            }
        }
    }

    @State private var section = 0
    @State private var working = false
    @State private var message = ""
    @State private var review: DeskDocumentVersions.Review?
    @State private var wifi: DeskWiFi.Snapshot?
    @State private var recent: [URL] = []
    @State private var pending: Choice?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("隐私记录审阅", systemImage: "hand.raised.square.on.square")
                .font(.system(size: 23, weight: .semibold)).foregroundStyle(LumaTheme.lavender)
            Picker("记录类型", selection: $section) {
                Text("文档旧版本").tag(0); Text("已知 Wi-Fi").tag(1); Text("最近文档").tag(2)
            }.pickerStyle(.segmented).frame(maxWidth: 425).disabled(working)
            Group {
                switch section {
                case 0: documents
                case 1: networks
                default: recentDocuments
                }
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 15))
            if working { ProgressView().controlSize(.small) }
            if !message.isEmpty { Text(message).font(.callout).foregroundStyle(LumaTheme.warm).textSelection(.enabled) }
        }
        .onChange(of: section) { _, value in
            message = ""
            if value == 2 { recent = NSDocumentController.shared.recentDocumentURLs }
        }
        .alert(pending?.title ?? "", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }), presenting: pending) { item in
            Button("取消", role: .cancel) {}
            Button("确认", role: .destructive) { execute(item) }
        } message: { item in Text(item.explanation) }
    }

    private var documents: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("选择本地文档，检查 macOS 为它保留的历史版本。")
                Spacer()
                Button("选择文档") {
                    let panel = NSOpenPanel()
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let file = panel.url { openDocument(file) }
                }.disabled(working)
            }
            if let review {
                Divider()
                HStack {
                    Text(review.document.lastPathComponent).font(.headline)
                    Spacer()
                    Button("加入栖光最近文档") {
                        NSDocumentController.shared.noteNewRecentDocumentURL(review.document)
                        message = "已加入最近文档。"
                    }
                    Button("刷新") { openDocument(review.document) }
                }.disabled(working)
                if review.rows.isEmpty { Text("没有可移除的本地旧版本。").foregroundStyle(.secondary) }
                if review.protectedCount > 0 {
                    Text("另有 \(review.protectedCount) 个正在冲突或尚未下载的版本。").font(.caption).foregroundStyle(.secondary)
                }
                ForEach(review.rows) { row in
                    HStack {
                        Image(systemName: "clock.arrow.circlepath").foregroundStyle(LumaTheme.secondary)
                        Text(row.version.localizedName ?? review.document.lastPathComponent).lineLimit(1)
                        Spacer()
                        Text(row.version.modificationDate.map(lumaTime) ?? "日期未知")
                            .font(.caption).foregroundStyle(.secondary)
                        Button("移除旧版本") { pending = .version(row) }.disabled(working)
                    }
                }
            }
        }
    }

    private var networks: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Button("读取本机已知网络") { loadWiFi() }.disabled(working)
                Button("打开 Wi-Fi 设置") {
                    if let url = URL(string: "x-apple.systempreferences:com.apple.wifi-settings-extension") { NSWorkspace.shared.open(url) }
                }
            }
            Text("在 Wi-Fi 设置的「高级」中也可管理已知网络。当前网络和身份不明确的条目保留。")
                .font(.caption).foregroundStyle(.secondary)
            if let wifi {
                Divider()
                if wifi.unique.isEmpty { Text("macOS 没有提供可显示的已知网络。") }
                if !wifi.complete || wifi.connection == .unknown {
                    Text("macOS 未能完整确认当前连接或网络身份。请使用 Wi-Fi 设置继续操作。")
                        .font(.caption).foregroundStyle(LumaTheme.warm)
                }
                ForEach(wifi.unique, id: \.self) { value in
                    HStack {
                        Image(systemName: "wifi").foregroundStyle(LumaTheme.mint)
                        Text(DeskWiFi.safeName(value) ?? "名称不可安全显示").lineLimit(1)
                        Spacer()
                        if wifi.connection == .connected(value) { Text("当前网络").font(.caption).foregroundStyle(.secondary) }
                        Button("忘记网络") { pending = .network(value, wifi) }
                            .disabled(working || !wifi.removable(value))
                    }
                }
            }
        }
    }

    private var recentDocuments: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("这里列出你在栖光中登记的最近文档。Finder 的「最近使用」可查看此 Mac 的近期文件。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            HStack {
                Button("打开 Finder 最近使用") {
                    let resource = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app/Contents/Resources/MyLibraries/myDocuments.cannedSearch")
                    if FileManager.default.fileExists(atPath: resource.path), NSWorkspace.shared.open(resource) { return }
                    message = "请从 Finder 侧边栏打开「最近使用」。"
                }
                Button("清空栖光记录") { pending = .history }.disabled(recent.isEmpty)
            }
            if recent.isEmpty { Text("栖光的最近文档列表为空。").font(.caption).foregroundStyle(.secondary) }
            ForEach(recent, id: \.self) { url in
                HStack {
                    Text(url.lastPathComponent).lineLimit(1)
                    Spacer()
                    Button("查看旧版本") { section = 0; openDocument(url) }.disabled(working)
                }
            }
        }
    }

    private func openDocument(_ url: URL) {
        guard !working else { return }
        working = true; message = ""; review = nil
        Task {
            defer { working = false }
            do { review = try await Task.detached(priority: .userInitiated) { try DeskDocumentVersions.inspect(url) }.value }
            catch { message = error.localizedDescription }
        }
    }
    private func loadWiFi() {
        guard !working else { return }
        working = true; message = ""; wifi = nil
        Task {
            defer { working = false }
            do { wifi = try await Task.detached(priority: .userInitiated) { try DeskWiFi.snapshot() }.value }
            catch { message = error.localizedDescription }
        }
    }
    private func execute(_ choice: Choice) {
        guard !working else { return }
        working = true; message = ""
        Task {
            defer { working = false }
            do {
                switch choice {
                case .version(let entry):
                    review = nil
                    try await Task.detached(priority: .userInitiated) { try DeskDocumentVersions.remove(entry) }.value
                    message = "已移除所选旧版本。"
                    review = try await Task.detached(priority: .utility) { try DeskDocumentVersions.inspect(entry.document) }.value
                case .network(let data, let origin):
                    wifi = nil
                    try await Task.detached(priority: .userInitiated) { try DeskWiFi.forget(data, from: origin) }.value
                    message = "已核实这个网络从已知列表移除。"
                    wifi = try await Task.detached(priority: .utility) { try DeskWiFi.snapshot() }.value
                case .history:
                    NSDocumentController.shared.clearRecentDocuments(nil)
                    recent = NSDocumentController.shared.recentDocumentURLs
                    message = recent.isEmpty ? "栖光最近文档记录已清空。" : "请重新查看最近文档记录。"
                }
            } catch { message = error.localizedDescription }
        }
    }
}
