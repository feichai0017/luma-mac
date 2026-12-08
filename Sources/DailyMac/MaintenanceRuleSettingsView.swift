import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MaintenanceRuleSettingsView: View {
    let onChange: () -> Void
    @State private var expanded = false
    @State private var entries: [MaintenanceRuleStore.Entry] = []
    @State private var preview: Preview?
    @State private var feedback = ""
    @State private var busy = false
    private let scanner = AgentArtifactScanner()

    private struct Preview: Identifiable {
        let entry: MaintenanceRuleStore.Entry
        let replacing: UUID?
        let match: AgentArtifact?
        var id: UUID { entry.generation }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(entries) { entry in
                    HStack(spacing: 10) {
                        Toggle(isOn: Binding(get: { entry.enabled }, set: { update(entry, enabled: $0) })) {
                            Text(verbatim: entry.id).font(.callout.weight(.medium))
                        }.toggleStyle(.switch).controlSize(.small)
                        Spacer()
                        Text(entry.rule.mode == .review ? "可复核缓存" : "只统计").font(.caption).foregroundStyle(.secondary)
                        Button { update(entry, enabled: nil) } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("移除规则，保留所有文件")
                            .accessibilityLabel("移除规则 " + entry.id)
                    }.help(entry.rule.path + "\n" + entry.filename + "\nSHA-256 " + entry.rule.digest)
                }
                HStack {
                    Button("导入 YAML…") { choose() }.accessibilityIdentifier("rules.import")
                    Button("存储示例…") { saveExample() }.accessibilityIdentifier("rules.example")
                    if busy { ProgressView().controlSize(.small) }
                }.disabled(busy)
                if !feedback.isEmpty { Text(verbatim: feedback).font(.caption).foregroundStyle(.secondary) }
            }.padding(.top, 8)
        } label: {
            Label("自定义缓存规则", systemImage: "list.bullet.rectangle")
                .accessibilityIdentifier("rules.settings")
        }.padding(12).lumaGlassSurface(tint: LumaTheme.mint, radius: 12)
        .onChange(of: expanded) { _, open in if open { reload() } }
        .sheet(item: $preview) { draft in
            VStack(alignment: .leading, spacing: 12) {
                Text(draft.replacing == nil ? "核对新规则" : "核对规则更新").font(.title3.bold())
                Text(verbatim: draft.entry.id).font(.headline)
                Text(verbatim: "~/" + draft.entry.rule.path).font(.callout.monospaced()).textSelection(.enabled)
                if let match = draft.match {
                    Text("预览 · \(match.state.label) · \(match.complete ? "" : "至少 ")\(lumaBytes(match.allocatedBytes))")
                } else { Text("预览 · 当前没有可读取的匹配目录") }
                Text(draft.entry.rule.mode == .inspect ? "安装后只统计该目录。" :
                     "目录至少 \(draft.entry.rule.minimumAgeHours) 小时未写入，才可手动复核并移入废纸篓。")
                    .font(.callout).foregroundStyle(.secondary)
                if let source = draft.entry.rule.source {
                    Text(verbatim: "声明来源  " + source + (draft.entry.rule.revision.map { " @ " + $0 } ?? ""))
                        .font(.caption).textSelection(.enabled)
                }
                Text(verbatim: draft.entry.filename + "  ·  SHA-256 " + draft.entry.rule.digest)
                    .font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Spacer()
                    Button("取消") { preview = nil }.keyboardShortcut(.cancelAction)
                    Button(draft.replacing == nil ? "使用规则" : "更新规则") {
                        do {
                            try scanner.customRules.install(draft.entry, replacing: draft.replacing)
                            feedback = "已保存 " + draft.entry.id
                            reload(); onChange()
                        } catch { feedback = error.localizedDescription }
                        preview = nil
                    }.buttonStyle(LumaButton(primary: true)).accessibilityIdentifier("rules.install")
                }
            }.padding(22).frame(minWidth: 490, maxWidth: 610)
        }
    }

    private func reload() {
        do { entries = try scanner.customRules.list().sorted { $0.id < $1.id } }
        catch { entries = []; feedback = error.localizedDescription }
    }

    private func update(_ entry: MaintenanceRuleStore.Entry, enabled: Bool?) {
        do {
            try scanner.customRules.change(entry, enabled: enabled)
            feedback = enabled == nil ? "已移除规则。" : ""
            reload(); onChange()
        } catch { feedback = error.localizedDescription; reload() }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["yaml", "yml"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        panel.prompt = "预览规则"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true
        let scanner = self.scanner
        Task { @MainActor in
            defer { busy = false }
            do {
                preview = try await Task.detached(priority: .userInitiated) {
                    let document = try MaintenanceRule.readDocument(at: url)
                    let draft = try scanner.customRules.preview(document: document, filename: url.lastPathComponent)
                    return Preview(entry: draft.entry, replacing: draft.replacing, match: scanner.preview(draft.entry))
                }.value
                feedback = ""
            } catch { feedback = error.localizedDescription }
        }
    }

    private func saveExample() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "codex-renderer-shaders.yaml"
        if let type = UTType(filenameExtension: "yaml") { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try (MaintenanceRule.example + "\n").write(to: url, atomically: true, encoding: .utf8) }
        catch { feedback = error.localizedDescription }
    }
}
