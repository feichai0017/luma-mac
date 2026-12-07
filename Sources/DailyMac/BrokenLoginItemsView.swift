import AppKit
import SwiftUI

struct BrokenLoginItemsView: View {
    private let scanner = BrokenLoginItems()
    @State private var results: BrokenLoginItems.Result?
    @State private var busy = false
    @State private var selection: BrokenLoginItems.Row?
    @State private var status = ""
    @State private var onlyMissing = true
    @State private var limit = 30
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("失效启动项", systemImage: "power.circle").font(.title2.bold())
                Text("检查当前用户 Library/LaunchAgents 中的配置，核对绝对路径指向的可执行文件。").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("扫描用户启动项", systemImage: "arrow.clockwise") { scan() }
                        .accessibilityIdentifier("login.review.scan")
                    Button("打开登录项设置") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") { NSWorkspace.shared.open(url) }
                    }
                    Spacer()
                    if busy { ProgressView().controlSize(.small) }
                }
                if let results {
                    let missing = results.rows.filter { $0.status == .missing }.count
                    let rows = onlyMissing ? results.rows.filter { $0.status == .missing } : results.rows
                    HStack {
                        Text("已读取 \(results.rows.count) 项 · \(missing) 项目标缺失").font(.headline)
                        Spacer()
                        Toggle("只看目标缺失", isOn: $onlyMissing).toggleStyle(.switch)
                    }
                    if results.partial { Text("达到读取上限或目录读取中断，结果可能不完整。").font(.caption) }
                    if rows.isEmpty { Text(onlyMissing ? "当前样本里没有确认缺失的可执行目标。" : "当前用户目录没有可审阅的 plist。").foregroundStyle(.secondary) }
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(rows.prefix(limit)) { row in
                            VStack(alignment: .leading, spacing: 5) {
                                HStack {
                                    Text(row.label.isEmpty ? row.file : row.label).font(.headline).lineLimit(1)
                                    Spacer()
                                    Text(row.status.rawValue).font(.caption.bold())
                                        .foregroundStyle(row.status == .missing ? Color.orange : .secondary)
                                }
                                Text(row.file).font(.caption.monospaced()).textSelection(.enabled)
                                if let target = row.target { Text(target).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled) }
                                HStack {
                                    Text(row.reason).font(.caption).foregroundStyle(.secondary)
                                    Spacer()
                                    Button("在 Finder 定位") { NSWorkspace.shared.activateFileViewerSelecting([scanner.folder.appendingPathComponent(row.file)]) }.buttonStyle(.link)
                                    if row.status == .missing {
                                        Button("移至废纸篓…") { selection = row }.buttonStyle(.link)
                                    }
                                }
                            }.padding(12).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                        }
                    }.animation(reduceMotion ? nil : .easeInOut(duration: 0.16), value: onlyMissing)
                    if rows.count > limit { Button("显示更多") { limit += 30 } }
                }
                if !status.isEmpty { Text(status).font(.callout).textSelection(.enabled) }
            }.padding(20).frame(maxWidth: .infinity, alignment: .leading).disabled(busy)
        }
        .alert(item: $selection) { row in
            Alert(title: Text("移至废纸篓？"), message: Text(row.file + "\n将重新检查配置身份与启动目标。已载入的任务可持续到注销。若需恢复，可将文件从废纸篓拖回 ~/Library/LaunchAgents。"),
                  primaryButton: .destructive(Text("移动此项")) { scan(removing: row) }, secondaryButton: .cancel(Text("取消")))
        }
    }
    private func scan(removing row: BrokenLoginItems.Row? = nil) {
        guard !busy else { return }
        busy = true; status = ""
        let scanner = scanner
        Task { @MainActor in
            defer { busy = false }
            if let row {
                do {
                    let moved = try await Task.detached(priority: .userInitiated) { try scanner.trash(row) }.value
                    status = "已移至废纸篓：" + (moved?.lastPathComponent ?? row.file)
                } catch { status = error.localizedDescription }
            }
            do {
                results = try await Task.detached(priority: .utility) { try scanner.scan() }.value
                limit = 30
            } catch { results = nil; status = error.localizedDescription }
        }
    }
}
