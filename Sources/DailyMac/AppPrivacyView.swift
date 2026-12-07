import AppKit
import SwiftUI

struct AppPrivacyView: View {
    @State private var apps: [CareInstalledApp] = []
    @State private var selected: URL?
    @State private var busy = false
    @State private var query = ""
    @State private var openingError: String?
    private var filtered: [CareInstalledApp] {
        apps.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.bundleID?.localizedCaseInsensitiveContains(query) == true }
    }
    private var current: CareInstalledApp? { apps.first { $0.url == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("应用权限", systemImage: "hand.raised").font(.title3.weight(.semibold))
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("刷新应用") { refresh() }.buttonStyle(LumaButton()).disabled(busy)
            }
            Text("选择应用查看 Info.plist 中声明的访问用途。当前授权状态由 macOS 管理，可在对应的系统设置页面核对或更改。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            HStack {
                TextField("搜索应用名称或标识符", text: $query).textFieldStyle(.roundedBorder)
                Picker("查看", selection: $selected) {
                    Text("全部权限类别").tag(nil as URL?)
                    ForEach(filtered) { app in Text(app.name).tag(Optional(app.url)) }
                }.labelsHidden().frame(maxWidth: 230)
            }
            if let app = current {
                VStack(alignment: .leading, spacing: 4) {
                    Text(app.name).font(.headline)
                    Text(app.bundleID ?? app.url.lastPathComponent).font(.caption.monospaced()).foregroundStyle(LumaTheme.secondary)
                }
                if !AppPrivacyCategory.all.contains(where: { !$0.declarations(for: app).isEmpty }) {
                    Text("该应用的主 Info.plist 没有列出下方类别的用途说明。系统设置仍可能有此应用的授权记录。")
                        .font(.callout).foregroundStyle(LumaTheme.warm)
                }
            }
            ForEach(AppPrivacyCategory.all) { category in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Image(systemName: category.icon).foregroundStyle(LumaTheme.lavender).frame(width: 22)
                        Text(category.name).font(.subheadline.weight(.semibold))
                        Spacer()
                        Button("系统设置") { open(category) }
                            .accessibilityLabel("打开" + category.name + "系统设置")
                    }
                    if let app = current {
                        let declared = category.declarations(for: app)
                        ForEach(declared, id: \.0) { key, reason in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(verbatim: key).font(.caption2.monospaced()).foregroundStyle(LumaTheme.secondary)
                                Text(verbatim: reason).font(.callout).textSelection(.enabled)
                            }.padding(.leading, 28)
                        }
                        if declared.isEmpty && !category.keys.isEmpty {
                            Text("主 Info.plist 未提供该类用途说明").font(.caption).foregroundStyle(LumaTheme.secondary).padding(.leading, 28)
                        }
                    }
                }.padding(11).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 10))
            }
            if let openingError { Text(openingError).font(.caption).foregroundStyle(LumaTheme.warm) }
        }
        .task { refresh() }
        .onChange(of: query) { _, _ in
            if let selected, !filtered.contains(where: { $0.url == selected }) { self.selected = nil }
        }
    }

    private func refresh() {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            apps = await Task.detached(priority: .utility) { CareApps.inventory() }.value
            if let selected, !apps.contains(where: { $0.url == selected }) { self.selected = nil }
            busy = false
        }
    }

    private func open(_ category: AppPrivacyCategory) {
        openingError = nil
        if !NSWorkspace.shared.open(category.settingsURL) {
            let opened = NSWorkspace.shared.open(AppPrivacyCategory.rootURL)
            openingError = opened ? "请在“隐私与安全性”中选择“\(category.name)”。" : "请从苹果菜单打开“系统设置 → 隐私与安全性 → \(category.name)”。"
        }
    }
}
