import AppKit
import SwiftUI

struct LocalModelsView: View {
    @State private var index: LocalModelIndex?
    @State private var stage = 0
    @State private var busy = false
    @State private var notice: String?
    @State private var filter: LocalModelStore?
    @State private var selected: LocalModel?
    @State private var count = 12
    @State private var moveInProgress = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack {
                Label("本地模型", systemImage: "shippingbox").font(.title3.bold())
                Spacer()
                Button(busy ? "正在盘点…" : index == nil ? "盘点模型" : "重新盘点") { stage += 1 }
                    .disabled(busy || moveInProgress)
            }
            Text("检查 Ollama 标签、Hugging Face 快照与 LM Studio 模型目录。")
                .foregroundStyle(.secondary).font(.callout)
            if let index {
                HStack(spacing: 24) {
                    stat("已登记文件大小", index.uniqueBytes)
                    stat("多项引用", index.sharedBytes)
                    stat("未匹配引用的 blob", index.unmatchedBlobBytes)
                    Spacer()
                }
                Divider()
                HStack {
                    Picker("模型仓库", selection: $filter) {
                        Text("所有仓库").tag(Optional<LocalModelStore>.none)
                        ForEach(LocalModelStore.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Spacer()
                }
                let rows = index.rows.filter { filter == nil || $0.store == filter }
                if rows.isEmpty { Text("当前范围内没有找到可识别的模型。").foregroundStyle(.secondary) }
                ForEach(rows.prefix(count)) { model in
                    HStack(spacing: 10) {
                        Image(systemName: model.store == .lmStudio ? "cpu" : "square.stack.3d.up")
                            .foregroundStyle(model.candidate == nil ? .secondary : Color.mint)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(model.title).lineLimit(1).truncationMode(.middle)
                            Text(model.store.rawValue + (model.sharedBytes > 0 ? " · 共用 " + bytes(model.sharedBytes) : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(bytes(model.referencedBytes)).monospacedDigit()
                        Button(model.candidate == nil ? "查看" : "预览清理") { selected = model }
                            .disabled(moveInProgress)
                    }
                    Divider()
                }
                if rows.count > count { Button("显示更多") { count += 20 }.buttonStyle(.link) }
                Text("总量按设备和文件编号去重。未匹配的 blob 可能属于其他版本或下载任务。")
                    .font(.caption).foregroundStyle(.secondary)
                if !index.partial.isEmpty {
                    Text("部分目录或引用未能完整读取：" + index.partial.map(\.rawValue).sorted().joined(separator: "、"))
                        .font(.caption).foregroundStyle(.orange)
                }
            }
            if let notice { Text(notice).foregroundStyle(.secondary).font(.callout) }
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 18))
        .task(id: stage) {
            guard stage > 0 else { return }
            busy = true
            let worker = Task.detached(priority: .utility) { try LocalModels.scan() }
            do {
                let fresh = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                index = fresh
                count = 12
                busy = false
            } catch {
                if !Task.isCancelled { busy = false; notice = error.localizedDescription }
            }
        }
        .sheet(item: $selected) { model in
            VStack(alignment: .leading, spacing: 14) {
                Text(model.title).font(.title2.bold()).lineLimit(2)
                Text(model.reason)
                let url = model.candidate?.url ?? model.location
                Text(verbatim: url.path).font(.callout.monospaced()).textSelection(.enabled)
                Text("文件大小 \(bytes(model.referencedBytes)) · 多项引用 \(bytes(model.sharedBytes))")
                if model.candidate != nil {
                    Text("确认后会将上面的单个文件移至废纸篓。该模型可在 LM Studio 中重新下载。").foregroundStyle(.secondary)
                }
                HStack {
                    Button("在 Finder 中显示") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    Spacer()
                    Button("关闭") { selected = nil }.keyboardShortcut(.cancelAction)
                    if model.candidate != nil {
                        Button("移至废纸篓", role: .destructive) {
                            selected = nil
                            moveInProgress = true
                            Task {
                                do {
                                    try await Task.detached(priority: .userInitiated) { try LocalModels.trash(model) }.value
                                    notice = model.title + " 已移至废纸篓。"
                                } catch { notice = error.localizedDescription }
                                moveInProgress = false
                                stage += 1
                            }
                        }
                    }
                }
            }.padding(24).frame(width: 530)
        }
    }

    private func stat(_ title: String, _ size: Int64) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(bytes(size)).font(.system(size: 19, weight: .semibold, design: .rounded)).monospacedDigit()
        }
    }

    private func bytes(_ value: Int64) -> String { ByteCountFormatter.string(fromByteCount: value, countStyle: .file) }
}
