import SwiftUI

struct CPACompatibleUpstreamsView: View {
    @ObservedObject private var manager = CPAInstallModel.shared
    @State private var snapshot = CPACompatibleStore.Snapshot()
    @State private var expanded = false
    @State private var loaded = false
    @State private var editor: CPACompatibleUpstream?
    @State private var removing: CPACompatibleUpstream?
    @State private var issue = ""
    @State private var busy = false
    private let store = CPACompatibleStore(root: CPAReleaseStore.standard.root)

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                Text(manager.service == nil ? "配置 OpenAI 兼容的 API 地址和模型。下次启动托管 CPA 时生效。" : "托管 CPA 正在运行。停止服务后可编辑上游。")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(snapshot.upstreams) { row in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(row.name).font(.callout.weight(.medium))
                            Text((URL(string: row.base)?.host ?? row.base) + " · " + String(row.models.count) + " 个模型")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("编辑") { editor = row }
                        Button("移除", role: .destructive) { removing = row }
                    }.disabled(!editable)
                }
                HStack {
                    Button { editor = CPACompatibleUpstream(name: "", base: "", models: []) } label: {
                        Label("添加上游", systemImage: "plus")
                    }.disabled(!editable)
                    Button("重新载入") { reload() }.disabled(busy)
                }
                if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(.secondary) }
            }.padding(.top, 6)
        } label: { Label("托管 CPA · 兼容 API 上游", systemImage: "server.rack") }
        .accessibilityIdentifier("cpa.compatible.upstreams")
        .onChange(of: expanded) { _, value in if value { reload() } }
        .sheet(item: $editor) { row in
            CPACompatibleEditor(entry: row, isEditing: snapshot.upstreams.contains { $0.id == row.id },
                                expected: snapshot.revision, store: store, saved: reload)
        }
        .alert(item: $removing) { row in
            Alert(title: Text("移除 " + row.name + "？"), message: Text("下次启动时将移除这组模型，并删除栖光为此上游保存的密钥。"),
                  primaryButton: .destructive(Text("移除")) { remove(row) }, secondaryButton: .cancel(Text("取消")))
        }
    }
    private var editable: Bool { loaded && !busy && !manager.busy && manager.service == nil }
    private func reload() {
        do { snapshot = try store.snapshot(); loaded = true; issue = "" }
        catch { loaded = false; issue = error.localizedDescription }
    }
    private func remove(_ row: CPACompatibleUpstream) {
        let revision = snapshot.revision
        busy = true
        Task {
            defer { busy = false }
            do { try await Task.detached { try store.remove(row.id, expected: revision) }.value; reload() }
            catch { issue = error.localizedDescription }
        }
    }
}

private struct CPACompatibleEditor: View {
    @Environment(\.dismiss) private var dismiss
    let entry: CPACompatibleUpstream
    let isEditing: Bool
    let expected: UUID?
    let store: CPACompatibleStore
    let saved: () -> Void
    @State private var name: String
    @State private var base: String
    @State private var models: String
    @State private var key = ""
    @State private var issue = ""
    @State private var busy = false

    init(entry: CPACompatibleUpstream, isEditing: Bool, expected: UUID?, store: CPACompatibleStore, saved: @escaping () -> Void) {
        self.entry = entry; self.isEditing = isEditing; self.expected = expected; self.store = store; self.saved = saved
        _name = State(initialValue: entry.name); _base = State(initialValue: entry.base)
        _models = State(initialValue: entry.models.joined(separator: "\n"))
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(isEditing ? "编辑兼容上游" : "添加兼容上游").font(.title2.bold())
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                GridRow { Text("名称"); TextField("例如 my-provider", text: $name) }
                GridRow { Text("API 基址"); TextField("https://api.example.com/v1", text: $base) }
                GridRow { Text("API Key"); SecureField(isEditing && base == entry.base ? "留空以保留已存密钥" : "服务商提供的密钥", text: $key) }
            }.textFieldStyle(.roundedBorder)
            Text("模型 ID · 每行一个").font(.callout.weight(.medium))
            TextEditor(text: $models).font(.system(.body, design: .monospaced)).frame(minHeight: 86)
                .accessibilityLabel("上游模型 ID，每行一个")
            if !issue.isEmpty { Text(issue).font(.caption).foregroundStyle(.secondary) }
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { commit() }.keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty || base.isEmpty || models.isEmpty || ((!isEditing || base != entry.base) && key.isEmpty))
            }
        }.padding(20).frame(width: 470).disabled(busy).interactiveDismissDisabled(busy)
    }
    private func commit() {
        var draft = entry
        draft.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.base = base.trimmingCharacters(in: .whitespacesAndNewlines)
        draft.models = models.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let newKey = key, value = draft
        busy = true
        Task {
            defer { busy = false }
            do {
                try await Task.detached { try store.save(value, newKey: newKey, expected: expected) }.value
                key = ""; saved(); dismiss()
            } catch { issue = error.localizedDescription }
        }
    }
}
