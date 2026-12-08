import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct CPAImportView: View {
    let service: CPAManagedService
    @State private var rows: [CPAImport.Row] = []
    @State private var selected = Set<UUID>()
    @State private var message = ""
    @State private var busy = false
    @State private var opened = false
    @State private var operation: Task<Void, Never>?

    var body: some View {
        DisclosureGroup(isExpanded: $opened) {
            VStack(alignment: .leading, spacing: 8) {
                Text("选择 Codex 或 Antigravity 的标准 CPA 账号导出。核对后，所选副本将保存到这台 Mac 的托管账号池。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("选择导出文件…", action: choose).disabled(busy)
                        .accessibilityIdentifier("cpa.import.choose")
                    if !rows.isEmpty { Button("清除预览") { clear() }.disabled(busy) }
                    if busy { ProgressView().controlSize(.small) }
                }
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 3) {
                        Toggle(isOn: Binding(get: { selected.contains(row.id) }, set: { value in
                            if value { selected.insert(row.id) } else { selected.remove(row.id) }
                        })) {
                            HStack {
                                Text(verbatim: row.file.lastPathComponent).lineLimit(1)
                                if let record = row.record {
                                    Text(verbatim: record.provider + " · " + record.email)
                                        .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                                Text(row.status.label).font(.caption)
                            }
                        }.toggleStyle(.checkbox).disabled(busy || ![.ready, .failed].contains(row.status))
                        if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary) }
                    }
                }
                if !rows.isEmpty {
                    Button("导入所选 \(selected.count) 项", action: apply).disabled(busy || selected.isEmpty)
                        .accessibilityIdentifier("cpa.import.apply")
                }
                if !message.isEmpty { Text(message).font(.caption).foregroundStyle(.secondary) }
            }.padding(.top, 7)
        } label: { Label("从导出文件导入账号", systemImage: "square.and.arrow.down") }
        .onChange(of: opened) { _, expanded in if !expanded { clear() } }
        .onDisappear { clear() }
    }

    private func clear() {
        operation?.cancel()
        operation = nil
        rows = []
        selected.removeAll()
        message = ""
        busy = false
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.json]
        panel.prompt = "预览"
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        clear()
        guard (1...32).contains(urls.count) else { message = "每次可选择 1 至 32 个文件。"; return }
        busy = true
        operation = Task { @MainActor in
            do {
                let index = try await CPAImport.index(service)
                let preview = try await Task.detached(priority: .utility) { try CPAImport.preview(files: urls, existing: index) }.value
                try Task.checkCancellation()
                rows = preview
                message = "请选择要加入账号池的文件。"
            } catch {
                guard !Task.isCancelled else { return }
                message = (error as? CPAImport.Failure)?.message ?? "无法核对账号池，请在确认服务运行后重试。"
            }
            busy = false
        }
    }

    private func apply() {
        let chosen = rows.filter { selected.contains($0.id) && [.ready, .failed].contains($0.status) }
        guard !chosen.isEmpty, !busy else { return }
        let folder = service.config.deletingLastPathComponent().appendingPathComponent("accounts", isDirectory: true)
        busy = true
        message = ""
        operation = Task { @MainActor in
            for row in chosen {
                guard !Task.isCancelled else { return }
                do {
                    let index = try await CPAImport.index(service)
                    try Task.checkCancellation()
                    let status = try await Task.detached(priority: .userInitiated) {
                        guard service.process.isRunning else { throw CPAImport.Failure("托管服务已停止。") }
                        return try CPAImport.install(row, into: folder, existing: index)
                    }.value
                    guard !Task.isCancelled, let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
                    rows[i].status = status
                    rows[i].detail = ""
                } catch {
                    guard !Task.isCancelled, let i = rows.firstIndex(where: { $0.id == row.id }) else { return }
                    rows[i].status = .failed
                    rows[i].detail = (error as? CPAImport.Failure)?.message ?? "无法核对托管服务。可以单独选中并重试。"
                }
                selected.remove(row.id)
            }
            busy = false
        }
    }
}
