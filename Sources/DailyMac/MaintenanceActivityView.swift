import SwiftUI

private struct ActivityRow: Identifiable {
    enum Source: String, CaseIterable { case scan = "空间扫描", agent = "Agent 清理", cloud = "云盘回收" }
    let id: String
    let date: Date
    let source: Source
    let title: String
    let detail: String

    var icon: String {
        switch source {
        case .scan: return "viewfinder"
        case .agent: return "archivebox"
        case .cloud: return "icloud"
        }
    }

    static func load() -> (rows: [Self], warnings: [String]) {
        var rows: [Self] = []
        var warnings: [String] = []
        do {
            rows += try ScanActivityStore().read().map {
                Self(id: "scan." + $0.id.uuidString, date: $0.date, source: .scan,
                     title: "扫描完成", detail: "候选空间 " + ($0.partial ? "至少 " : "") + lumaBytes($0.bytes) + " · " + String($0.locations) + " 个位置")
            }
        } catch { warnings.append("扫描历史无法读取") }
        do {
            let result = try AgentCleanupJournal.standard.history()
            if result.unreadable > 0 { warnings.append("有 " + String(result.unreadable) + " 条 Agent 收据无法读取") }
            rows += result.rows.map {
                let status: String
                switch $0.phase {
                case .restored: status = "已放回"
                case .trashed: status = "已移至废纸篓"
                case .unchanged: status = "原件在位"
                case .moving, .restoring: status = "待核对"
                }
                return Self(id: "agent." + $0.id.uuidString, date: $0.date, source: .agent,
                     title: $0.original.lastPathComponent, detail: status + " · " + lumaBytes($0.bytes))
            }
        } catch { warnings.append("Agent 清理收据无法读取") }
        do {
            rows += try CloudTrashJournal().read().map {
                let status: String
                switch $0.phase {
                case .restored: status = "已恢复"
                case .trashed: status = "已回收"
                case .unchanged: status = "原件在位"
                case .trashPending, .restorePending: status = "待核对"
                }
                return Self(id: "cloud." + $0.id.uuidString, date: $0.date, source: .cloud,
                     title: $0.item.name, detail: [$0.owner.provider.rawValue, $0.owner.title, status].filter { !$0.isEmpty }.joined(separator: " · "))
            }
        } catch { warnings.append("云盘回收收据无法读取") }
        rows.sort { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
        return (rows, warnings)
    }
}

struct MaintenanceActivityView: View {
    @State private var source: ActivityRow.Source?
    @State private var snapshot: [ActivityRow] = []
    @State private var warnings: [String] = []
    @State private var revision = 0
    @State private var limit = 30
    @State private var loading = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var openTool: (String) -> Void

    var body: some View {
        let rows = source.map { selected in snapshot.filter { $0.source == selected } } ?? snapshot
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Label("整理活动", systemImage: "clock.arrow.circlepath").font(.title2.weight(.semibold))
                Spacer()
                Button { revision += 1 } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(LumaButton()).disabled(loading)
                    .accessibilityLabel("刷新整理活动").accessibilityIdentifier("activity.refresh")
            }
            Picker("记录来源", selection: $source) {
                Text("全部").tag(nil as ActivityRow.Source?)
                ForEach(ActivityRow.Source.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }.pickerStyle(.segmented).labelsHidden()
            .onChange(of: source) { _, _ in limit = 30 }
            if !warnings.isEmpty { Text(warnings.joined(separator: " · ")).font(.callout).foregroundStyle(LumaTheme.warm) }
            if loading {
                ProgressView().frame(maxWidth: .infinity)
            } else if rows.isEmpty {
                ContentUnavailableView("还没有这类记录", systemImage: "clock",
                    description: Text("完成空间扫描、清理 Agent 产物或回收云盘文件后，可在这里查看。"))
            } else {
                Text("按首次操作时间排序，回收收据显示最后一次登记的状态。").font(.caption).foregroundStyle(LumaTheme.secondary)
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rows.prefix(limit)) { row in
                        Button { open(row.source) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: row.icon).frame(width: 34, height: 34)
                                    .foregroundStyle(LumaTheme.mint).background(LumaTheme.mint.opacity(0.10), in: RoundedRectangle(cornerRadius: 9))
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(row.title).lineLimit(1).font(.body.weight(.medium))
                                    Text(row.detail).font(.caption).foregroundStyle(LumaTheme.secondary)
                                }
                                Spacer()
                                Text(row.date.formatted(date: .abbreviated, time: .shortened)).font(.caption.monospacedDigit())
                                    .foregroundStyle(LumaTheme.secondary)
                                Image(systemName: "chevron.right").font(.caption2)
                            }.padding(.vertical, 8).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityElement(children: .combine)
                        Divider().overlay(LumaTheme.line)
                    }
                }
                if rows.count > limit {
                    Button("显示更多（共 " + String(rows.count) + " 条）") { limit += 30 }.buttonStyle(.link)
                }
            }
        }
        .task(id: revision) {
            loading = true
            let result = await Task.detached(priority: .utility) { ActivityRow.load() }.value
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.15)) {
                snapshot = result.rows; warnings = result.warnings; loading = false
            }
        }
    }

    private func open(_ source: ActivityRow.Source) {
        if source == .cloud { openTool("remote"); return }
        let page: LumaPage = source == .agent ? .recovery : .overview
        NotificationCenter.default.post(name: .lumaOpenPage, object: page.rawValue)
    }
}
