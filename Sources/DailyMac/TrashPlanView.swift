import SwiftUI

struct CleanupPreview: View {
    let items: [CacheItem]
    let close: (Bool) -> Void
    @State private var confirming = false
    @State private var inProgress = false
    @State private var result: CacheTrashResult?
    private var eligible: [CacheItem] { items.filter(CacheTrash.canMove) }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(result == nil ? "核对所选项目" : "操作结果").font(.title2.bold())
            if let result {
                Text("已移到废纸篓 \(result.moved.count) 项，跳过 \(result.skipped.count) 项。")
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(result.moved, id: \.self) { Label($0, systemImage: "checkmark.circle") }
                        ForEach(result.skipped, id: \.self) { Text($0).foregroundStyle(LumaTheme.warm) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                Text("可在 Finder 的废纸篓中放回文件。清空废纸篓后才会释放磁盘空间。")
                    .font(.caption).foregroundStyle(LumaTheme.secondary)
                HStack { Spacer(); Button("完成") { close(!result.moved.isEmpty) }.buttonStyle(LumaButton(primary: true)).keyboardShortcut(.defaultAction) }
            } else {
                Text("选中 \(items.count) 个位置，其中 \(eligible.count) 个可移到废纸篓。")
                    .foregroundStyle(LumaTheme.secondary)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(items) { item in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack { Text(item.title).font(.headline); Spacer(); Text(lumaBytes(item.bytes)).monospacedDigit() }
                                Text(item.path).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                                Text(CacheTrash.canMove(item) ? "可移到废纸篓 · 可重新下载或生成" : "仅查看")
                                    .font(.caption).foregroundStyle(CacheTrash.canMove(item) ? LumaTheme.mint : LumaTheme.secondary)
                            }
                        }
                    }.padding(2)
                }
                HStack {
                    Button("关闭") { close(false) }.keyboardShortcut(.cancelAction).disabled(inProgress)
                    Spacer()
                    if inProgress { ProgressView().controlSize(.small) }
                    Button("移到废纸篓（\(eligible.count)）") { confirming = true }
                        .buttonStyle(LumaButton(primary: true)).disabled(eligible.isEmpty || inProgress)
                }
            }
        }.padding(24).frame(width: 580, height: 405)
            .foregroundStyle(LumaTheme.text).background(LumaTheme.base).preferredColorScheme(.dark)
            .interactiveDismissDisabled(inProgress || result != nil)
            .alert("将 \(eligible.count) 个缓存目录移到废纸篓？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("移到废纸篓", role: .destructive) {
                    inProgress = true
                    let rows = eligible
                    Task {
                        result = await Task.detached(priority: .userInitiated) { CacheTrash.move(rows) }.value
                        inProgress = false
                    }
                }
            } message: { Text("请先结束使用这些缓存的构建和下载任务。仅处理标为可移动的目录。") }
    }
}
