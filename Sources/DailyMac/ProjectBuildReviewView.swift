import AppKit
import SwiftUI

struct ProjectBuildReviewView: View {
    @State private var report: ProjectBuildReport?
    @State private var selection = Set<String>()
    @State private var feedback = ""
    @State private var receipts: [AgentArtifactReceipt] = []
    @State private var busy = false
    @State private var confirm = false

    private var chosen: [ProjectBuildItem] { report?.items.filter { selection.contains($0.id) } ?? [] }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("项目构建产物", systemImage: "shippingbox").font(.title3.weight(.semibold))
                Spacer()
                AgentCleanupHistoryButton { if let report { scan(report.root) } }.disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                Button("选择项目") { choose() }.buttonStyle(LumaButton(primary: true)).disabled(busy)
                if let report {
                    Button { scan(report.root) } label: { Image(systemName: "arrow.clockwise") }.help("重新扫描").disabled(busy)
                }
            }
            Text("检查 build、dist、out、artifacts、target 和 output 目录内至少 64 MiB 的镜像和归档，也可识别常见多包项目的输出目录。请核对这些文件是否仍用于发布、复现或恢复。")
                .font(.callout).foregroundStyle(LumaTheme.secondary)
            if let report {
                Text(report.root.path).font(.caption.monospaced()).foregroundStyle(LumaTheme.secondary).textSelection(.enabled)
                ProjectSessionFootprintView(root: report.root, locations: report.items.map(\.relative)).id(report.root.path + report.items.map(\.relative).joined())
                if report.partial { Text("达到扫描范围上限或部分目录不可读，当前展示已核对的文件。").font(.caption).foregroundStyle(LumaTheme.warm) }
                if report.items.isEmpty { Text("当前范围内未发现符合条件的大型归档。").font(.callout) }
                ForEach(report.items) { row in
                    HStack(spacing: 10) {
                        Toggle("选择 " + row.relative, isOn: Binding(get: { selection.contains(row.id) }, set: {
                            if $0 { selection.insert(row.id) } else { selection.remove(row.id) }
                        })).labelsHidden().toggleStyle(.checkbox).disabled(busy || row.status != nil)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(row.relative).font(.callout.monospaced()).lineLimit(2).textSelection(.enabled)
                            Text("\(row.kind) · 逻辑大小 \(lumaBytes(row.stamp.size)) · 修改于 " +
                                 Date(timeIntervalSince1970: Double(row.stamp.mtime)).formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(LumaTheme.secondary)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 3) {
                            Text(lumaBytes(row.allocated)).monospacedDigit()
                            Text(row.status ?? "来源待核对").font(.caption2).foregroundStyle(row.status == nil ? LumaTheme.mint : LumaTheme.secondary)
                        }
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([report.root.appendingPathComponent(row.relative)])
                        } label: { Image(systemName: "finder") }.help("在 Finder 中定位")
                    }.padding(9).background(LumaTheme.panel, in: RoundedRectangle(cornerRadius: 10))
                }
                if !chosen.isEmpty {
                    Button("核对所选 \(chosen.count) 项 · \(lumaBytes(chosen.reduce(0) { $0 + $1.allocated }))") {
                        confirm = true
                    }.buttonStyle(LumaButton(primary: true)).disabled(busy)
                }
            }
            if !feedback.isEmpty { Text(feedback).font(.callout).foregroundStyle(LumaTheme.warm) }
            ForEach(receipts) { item in
                Label(item.id + " · " + item.message, systemImage: item.moved ? "checkmark.circle" : "info.circle")
                    .font(.caption).foregroundStyle(item.moved ? LumaTheme.mint : LumaTheme.secondary)
            }
        }
        .padding(18).lumaGlassSurface(tint: LumaTheme.mint, radius: 18)
        .sheet(isPresented: $confirm) {
            VStack(alignment: .leading, spacing: 13) {
                Text("将所选项目归档移入废纸篓？").font(.title2.weight(.semibold))
                Text("未验证归档能否重新生成，也未判定写入者。移入废纸篓后可在 Finder 中找回。").font(.callout)
                    .foregroundStyle(LumaTheme.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(chosen) { item in Text(item.relative).font(.caption.monospaced()).textSelection(.enabled) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
                HStack {
                    Spacer()
                    Button("取消") { confirm = false }.keyboardShortcut(.cancelAction)
                    Button("移入废纸篓") {
                        confirm = false
                        if let report { move(report, ids: selection) }
                    }.buttonStyle(LumaButton(primary: true))
                }
            }.padding(20).frame(width: 490)
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "扫描项目"
        if panel.runModal() == .OK, let directory = panel.url { receipts = []; scan(directory) }
    }

    private func scan(_ directory: URL) {
        guard !busy else { return }
        selection = []; report = nil; busy = true; feedback = ""
        Task { @MainActor in
            defer { busy = false }
            do { report = try await Task.detached(priority: .utility) { try ProjectBuildReview().scan(directory) }.value }
            catch { feedback = error.localizedDescription }
        }
    }

    private func move(_ report: ProjectBuildReport, ids: Set<String>) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            receipts = await Task.detached(priority: .utility) { ProjectBuildReview().recycle(report, ids: ids) }.value
            busy = false
            scan(report.root)
        }
    }
}
