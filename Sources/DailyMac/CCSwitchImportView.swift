import AppKit
import SwiftUI

struct CCSwitchImportView: View {
    @ObservedObject var model: LocalGatewayModel
    @State private var preview: CCSwitchImport.Preview?
    @State private var busy = false
    @State private var issue = ""
    @State private var shown = false
    @State private var selected: UUID?
    @State private var manual = ""

    var body: some View {
        VStack(alignment: .leading) {
            Button("从 cc-switch 导入", systemImage: "square.and.arrow.down") { choose() }.disabled(busy)
            if busy { ProgressView().controlSize(.small) }
            if !shown && !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
        }
        .sheet(isPresented: $shown, onDismiss: { preview = nil; selected = nil; manual = ""; issue = "" }) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("导入 cc-switch 上游").font(.title2.bold())
                    Spacer()
                    Button("完成") { shown = false }.keyboardShortcut(.cancelAction)
                }
                if let preview {
                    Text("可识别 \(preview.candidates.count) 项 · 跳过 \(preview.skipped) 项" + (preview.limited ? " · 已达 256 条读取上限" : ""))
                        .font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 5) {
                            ForEach(preview.candidates) { item in
                                let exists = model.state.templates.contains(where: { $0.id == item.id })
                                Button {
                                    selected = item.id; manual = ""; issue = ""
                                } label: {
                                    HStack {
                                        Image(systemName: exists ? "checkmark.circle.fill" : selected == item.id ? "largecircle.fill.circle" : "circle")
                                        Text(item.name).lineLimit(1)
                                        Spacer()
                                        Text(item.client).font(.caption.monospaced())
                                        if exists { Text("已导入").font(.caption) }
                                    }.padding(6).contentShape(Rectangle())
                                }.buttonStyle(.plain).disabled(exists)
                            }
                        }
                    }.frame(maxHeight: 180)
                    if let item = preview.candidates.first(where: { $0.id == selected }),
                       !model.state.templates.contains(where: { $0.id == item.id }) {
                        Divider()
                        Text(item.endpoint.base).font(.callout.monospaced()).textSelection(.enabled)
                        Text(item.endpoint.tracks.map(\.label).sorted().joined(separator: " · "))
                        if let model = item.model { Text("默认模型  " + model) }
                        if !item.library.isEmpty {
                            Text("模型库  " + item.library.joined(separator: "、"))
                                .lineLimit(3).help(item.library.joined(separator: "\n"))
                        }
                        let existing = model.state.identities.first { $0.provider == .custom && $0.name == item.accountName }
                        if existing == nil {
                            SecureField(item.hasCredential ? "已有静态密钥，可在此替换" : "此上游的 API 密钥", text: $manual)
                                .textFieldStyle(.roundedBorder)
                            Text("确认后，所选上游的密钥保存至 macOS 钥匙串。模板保存后可另行分发给客户端。")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("同名账号已存在。端点和认证方式匹配时，将沿用这个账号及其现有密钥。")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("导入选中上游与模板") {
                            do {
                                try CCSwitchImport.install(item, manual: manual, state: model.state,
                                    add: { try model.add(name: $0, provider: .custom, secret: $1, endpoint: $2) },
                                    save: { try model.saveTemplate($0) }, remove: { try model.removeIdentity($0) })
                                selected = nil; manual = ""; issue = "所选模板已导入。"
                            } catch { issue = error.localizedDescription }
                        }
                        .disabled(existing == nil && !item.hasCredential && manual.isEmpty)
                    }
                    if preview.candidates.isEmpty { Text("未发现可导入的静态 Claude、Codex 或 OpenCode 上游。").foregroundStyle(.secondary) }
                }
                if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(LumaTheme.warm) }
            }.padding(22).frame(width: 520)
        }
    }
    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "选择 cc-switch.db"
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true; issue = ""; preview = nil; selected = nil; manual = ""
        Task {
            defer { busy = false }
            do {
                preview = try await Task.detached(priority: .utility) { try CCSwitchImport.read(url) }.value
                shown = true
            } catch { issue = "无法读取这个 cc-switch 数据库。请关闭 cc-switch 或选择完整的本地数据库副本。" }
        }
    }
}
