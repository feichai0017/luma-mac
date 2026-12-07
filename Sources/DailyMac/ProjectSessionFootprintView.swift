import SwiftUI

struct ProjectSessionFootprintView: View {
    let root: URL
    let locations: [String]
    @State private var result: ProjectSessionFootprint.Report?
    @State private var run = 0
    @State private var working = false
    @State private var message = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("关联会话与实际占用", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
                Spacer()
                Button(working ? "正在核对…" : "读取项目会话与工具参数") { run += 1 }.disabled(working)
            }
            if let result {
                Text("\(result.rows.count) 个项目会话 · \(result.files) 个独立产物文件 · 分配空间 \(lumaBytes(result.allocated))")
                Text("工具参数直接引用 \(lumaBytes(result.referencedBytes)) · 未发现路径引用 \(lumaBytes(result.allocated - result.referencedBytes)) · 独立会话日志 \(lumaBytes(result.transcriptBytes))")
                    .font(.caption).foregroundStyle(.secondary)
                DisclosureGroup("查看归属依据") {
                    Text("用记录中的工作目录匹配项目，通过工具的路径字段或补丁文件名匹配产物。引用可能源自读取或编辑。分配空间按设备和 inode 去重，OpenCode 共享数据库单独保留，APFS 克隆可能共享底层块。")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(result.rows) { item in
                        VStack(alignment: .leading) {
                            Text(item.client + " · " + item.id).font(.caption.monospaced()).textSelection(.enabled)
                            Text("工作目录 " + item.cwd).font(.caption).foregroundStyle(.secondary)
                            if !item.referenced.isEmpty { Text(item.referenced.joined(separator: "\n")).font(.caption.monospaced()).textSelection(.enabled) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 2)
                    }
                }
                if result.partial { Text("部分记录不可读或超出读取上限，以上是已核实的数量。").font(.caption).foregroundStyle(.secondary) }
            }
            if !message.isEmpty { Text(message).font(.caption) }
        }
        .task(id: run) {
            guard run > 0 else { return }
            working = true; result = nil; message = ""
            let worker = Task.detached(priority: .utility) { try ProjectSessionFootprint.inspect(root: root, locations: locations) }
            do {
                let value = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                if !Task.isCancelled { result = value; working = false }
            } catch { if !Task.isCancelled { message = error.localizedDescription; working = false } }
        }
    }
}
