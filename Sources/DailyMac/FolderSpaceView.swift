import AppKit
import Charts
import SwiftUI

struct FolderSpaceView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var root: URL?
    @State private var deep = false
    @State private var request = UUID()
    @State private var scanning = false
    @State private var report: CareCatalog?
    @State private var selected: FolderFileKind?
    @State private var issue: String?

    init(report: CareCatalog? = nil) {
        _report = State(initialValue: report)
    }

    private struct Slice: Identifiable {
        var id: FolderFileKind
        var total: FolderFileTotals
        var color: Color {
            switch id {
            case .document: LumaTheme.lavender
            case .archive: LumaTheme.warm
            case .audio: .teal
            case .video: .pink
            case .image: LumaTheme.mint
            case .shared: .cyan
            case .other: .gray
            }
        }
    }

    private func slices(_ report: CareCatalog) -> [Slice] {
        let rows: [Slice] = report.breakdown.map { (kind, total) in Slice(id: kind, total: total) }
        return rows.sorted { a, b in
            if a.total.bytes == b.total.bytes { return a.id.rawValue < b.id.rawValue }
            return a.total.bytes > b.total.bytes
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            HStack {
                Label("文件夹空间构成", systemImage: "chart.pie").font(.title2.bold())
                Spacer()
                if scanning { ProgressView().controlSize(.small); Button("取消") { root = nil; request = UUID(); scanning = false } }
                Button("选择文件夹…") {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false; panel.canChooseDirectories = true
                    if panel.runModal() == .OK, let folder = panel.url {
                        root = folder; deep = false; report = nil; selected = nil; request = UUID()
                    }
                }.buttonStyle(LumaButton(primary: true)).accessibilityIdentifier("folderSpace.choose")
            }
            Text("按普通本地文件的已分配磁盘空间统计。硬链接只计一次，跳过隐藏项、应用包、云端项目和其他卷。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            if let issue { Text(issue).foregroundStyle(LumaTheme.warm) }
            if let report {
                let rows = slices(report)
                let sum = rows.reduce(Int64(0)) { $0 + $1.total.bytes }
                HStack(spacing: 22) {
                    if sum > 0 {
                        Chart(rows) { row in
                            SectorMark(angle: .value("占用", row.total.bytes), innerRadius: .ratio(0.7), angularInset: 1.4)
                                .foregroundStyle(row.color).opacity(selected == nil || row.id == selected ? 1 : 0.45)
                        }.frame(width: 108, height: 108)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(report.root.lastPathComponent).font(.headline)
                        Text(lumaBytes(sum)).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
                        Text("已计量 " + String(rows.reduce(0) { $0 + $1.total.count }) + " 个独立文件").font(.caption)
                    }
                    Spacer()
                }.padding(16).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 15))
                if report.limited || report.skipped > 0 || report.cloudLocations > 0 {
                    Text("覆盖范围：跳过 " + String(report.skipped) + " 个不可读位置、" + String(report.cloudLocations) + " 个同步位置" + (report.limited ? "，已达本次遍历上限。" : "。")).font(.caption).foregroundStyle(LumaTheme.secondary)
                }
                if report.limited { Button("继续完整扫描") { root = report.root; deep = true; request = UUID() } }
                ForEach(rows) { row in
                    DisclosureGroup(isExpanded: Binding(get: { selected == row.id }, set: { value in
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { selected = value ? row.id : nil }
                    })) {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(row.total.largest) { file in
                                Button {
                                    NSWorkspace.shared.activateFileViewerSelecting([file.url])
                                } label: {
                                    HStack { Text(file.url.lastPathComponent).lineLimit(1).truncationMode(.middle); Spacer()
                                        Text(lumaBytes(file.stamp.allocated)).monospacedDigit(); Image(systemName:"arrow.up.right.square") }
                                }.buttonStyle(.plain).help(file.url.path)
                            }
                        }.font(.caption).padding(.top, 6)
                    } label: {
                        HStack { Circle().fill(row.color).frame(width: 9, height: 9); Text(row.id.rawValue)
                            Spacer(); Text(String(row.total.count) + " 个").foregroundStyle(.secondary)
                            Text(lumaBytes(row.total.bytes)).monospacedDigit().frame(minWidth: 80, alignment: .trailing) }
                    }
                }
            }
        }.task(id: request) {
            guard let root else { return }
            let cap = deep ? Int.max : CareFiles.fileLimit
            scanning = true; issue = nil
            let job = Task.detached(priority: .utility) { try CareFiles.scan(root, maxFiles: cap, measureSpace: true) }
            do {
                let result = try await withTaskCancellationHandler(operation: { try await job.value }, onCancel: { job.cancel() })
                guard !Task.isCancelled else { return }
                report = result
            } catch {
                guard !Task.isCancelled else { return }
                issue = error.localizedDescription
            }
            scanning = false
        }
    }
}
