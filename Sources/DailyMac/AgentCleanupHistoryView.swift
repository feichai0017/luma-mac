import SwiftUI

struct AgentCleanupHistoryButton: View {
    var onDismiss: () -> Void
    @State private var open = false

    var body: some View {
        Button { open = true } label: { Label("清理记录", systemImage: "clock.arrow.circlepath") }
            .buttonStyle(LumaButton()).sheet(isPresented: $open, onDismiss: onDismiss) {
                VStack(alignment: .trailing, spacing: 12) {
                    AgentCleanupHistoryView()
                    Button("完成") { open = false }.keyboardShortcut(.cancelAction)
                }.padding(20).frame(minWidth: 610, minHeight: 460)
            }
    }
}

struct AgentCleanupHistoryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var entries: [AgentCleanupEntry] = []
    @State private var restoring: UUID?
    @State private var expanded: UUID?
    @State private var error = ""
    @State private var onlyPending = false
    @State private var loaded = false

    private var active: [AgentCleanupEntry] { entries.filter { $0.phase != .restored && $0.phase != .unchanged } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 34, weight: .light)).symbolRenderingMode(.hierarchical).foregroundStyle(LumaTheme.mint)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Agent 清理记录").font(.title2.weight(.semibold))
                    Text("缓存和项目归档可逐项放回原目录。清空废纸篓后无法恢复。")
                        .font(.callout).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                Button { Task { await reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(LumaButton()).help("重新核对清理记录").accessibilityIdentifier("recovery.refresh").disabled(restoring != nil)
            }.padding(16).background(LinearGradient(colors: [LumaTheme.mint.opacity(0.13), LumaTheme.panel],
                                                    startPoint: .leading, endPoint: .trailing),
                                      in: RoundedRectangle(cornerRadius: 17))
            HStack {
                Picker("清理记录范围", selection: $onlyPending) {
                    Text("全部 \(entries.count)").tag(false)
                    Text("待放回 \(active.count)").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
            }
            if !error.isEmpty {
                Label(error, systemImage: "info.circle").font(.callout).foregroundStyle(LumaTheme.warm).textSelection(.enabled)
            }
            if !loaded {
                ProgressView().controlSize(.small)
            } else if (onlyPending ? active : entries).isEmpty {
                ContentUnavailableView(onlyPending ? "没有待放回的记录" : "还没有清理记录", systemImage: "archivebox",
                    description: Text("从「Agent 产物」或「项目构建产物」移入废纸篓后，记录会显示在这里。"))
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(onlyPending ? active : entries) { row in
                            VStack(alignment: .leading, spacing: 7) {
                                HStack(spacing: 11) {
                                    Image(systemName: row.phase == .restored ? "checkmark.circle.fill" : "tray.full")
                                        .foregroundStyle(LumaTheme.mint)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(row.original.lastPathComponent).font(.body.weight(.semibold)).lineLimit(1)
                                        Text("\(row.label) · \(lumaBytes(row.bytes)) · \(row.date.formatted(date: .abbreviated, time: .shortened))")
                                            .font(.caption).foregroundStyle(LumaTheme.secondary)
                                    }
                                    Spacer()
                                    switch row.phase {
                                    case .restored: Text("已放回").font(.caption).foregroundStyle(LumaTheme.mint)
                                    case .unchanged: Text("原件在位").font(.caption).foregroundStyle(LumaTheme.secondary)
                                    case .moving: Text("待核对").font(.caption).foregroundStyle(LumaTheme.warm)
                                    case .trashed, .restoring:
                                        Button {
                                            restoring = row.id
                                            Task { await restore(row.id) }
                                        } label: { Label("放回", systemImage: "arrow.uturn.backward") }
                                            .buttonStyle(LumaButton()).disabled(restoring != nil)
                                    }
                                    Button {
                                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { expanded = expanded == row.id ? nil : row.id }
                                    } label: { Image(systemName: expanded == row.id ? "chevron.up" : "chevron.down") }
                                        .buttonStyle(.plain).accessibilityLabel("查看文件位置")
                                }
                                if expanded == row.id {
                                    Text("原位置  " + row.original.path).textSelection(.enabled)
                                    if let trash = row.trash { Text("废纸篓  " + trash.path).textSelection(.enabled) }
                                }
                            }
                            .font(.caption)
                            .padding(12).background(.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task { await reload() }
    }

    @MainActor private func reload() async {
        do {
            let history = try await Task.detached(priority: .utility) { try AgentCleanupJournal.standard.history() }.value
            if !Task.isCancelled {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { entries = history.rows }
                error = history.unreadable == 0 ? "" : "另有 " + String(history.unreadable) + " 条记录无法读取。"
            }
        } catch { self.error = error.localizedDescription }
        loaded = true
    }

    @MainActor private func restore(_ id: UUID) async {
        defer { restoring = nil }
        do {
            try await Task.detached(priority: .userInitiated) { try AgentCleanupJournal.standard.restore(id: id) }.value
            await reload()
        } catch { self.error = error.localizedDescription }
    }
}
