import AppKit
import SwiftUI

struct AgentArtifactsView: View {
    @State private var inventory: [AgentInventoryItem] = []
    @State private var artifacts: [AgentArtifact] = []
    let initialRows: [AgentArtifact]
    let initialProduct: String?
    @Environment(\.dismiss) private var dismiss
    @State private var product = ""
    @State private var inventoryOpen = false
    @State private var workspace: URL?
    @State private var busy = false
    @State private var scanned = false
    private var visible: [AgentArtifact] {
        artifacts.filter { (product.isEmpty || $0.product == product) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 15) {
                Image(systemName: "list.bullet.rectangle")
                    .font(.system(size: 29, weight: .light)).foregroundStyle(LumaTheme.mint)
                    .frame(width: 56, height: 56).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 5) {
                    Text("数据位置").font(.system(size: 23, weight: .semibold))
                    Text(scanned ? "本机发现 \(inventory.filter(\.detected).count) 款工具，已识别 \(artifacts.count) 处数据" : "检查本机工具写入的缓存、会话和项目文件")
                        .font(.callout).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("完成") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("review.locations.done")
            }
            DisclosureGroup(isExpanded: $inventoryOpen) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(inventory) { item in
                        HStack(alignment: .firstTextBaseline) {
                            Image(systemName: item.detected ? "checkmark.circle.fill" : "circle.dashed")
                                .foregroundStyle(item.detected ? LumaTheme.mint : LumaTheme.secondary)
                            Text(item.name).font(.callout.weight(.medium))
                            Spacer()
                            Text(!item.installations.isEmpty ? "已发现程序" : item.detected ? "仅发现数据" : "常用位置未发现")
                                .font(.caption).foregroundStyle(LumaTheme.secondary)
                        }
                        .help((item.installations + item.dataRoots).joined(separator: "\n"))
                    }
                }.padding(.top, 7)
            } label: { Label("产品检测", systemImage: "app.connected.to.app.below.fill").font(.headline) }
            HStack {
                Button { chooseWorkspace() } label: { Label(workspace?.lastPathComponent ?? "选择项目文件夹", systemImage: "folder") }
                    .buttonStyle(LumaButton())
                if workspace != nil {
                    Button { workspace = nil; refresh() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help("移除项目文件夹")
                }
                Spacer()
                Picker("产品", selection: $product) {
                    Text("全部产品").tag("")
                    ForEach(inventory.filter { item in item.detected || artifacts.contains { $0.product == item.id } }) { item in
                        Text(item.name).tag(item.id)
                    }
                }.labelsHidden().fixedSize()
            }.disabled(busy)
            if let workspace, scanned {
                ProjectSessionFootprintView(root: workspace, locations: artifacts.filter { $0.source != "home" }.map(\.relativePath)).id(workspace.path + artifacts.map(\.signature).joined())
                Text("项目扫描只检查当前文件夹中有明确工具归属的位置。").font(.caption).foregroundStyle(LumaTheme.secondary)
            }
            if scanned && visible.isEmpty {
                Text("当前筛选下未发现已知数据位置。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary).padding(.vertical, 8)
            }
            LazyVStack(spacing: 0) {
                ForEach(visible) { item in
                    HStack(spacing: 11) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 7) {
                                Text(inventory.first { $0.id == item.product }?.name ?? item.product).font(.callout.weight(.semibold))
                                Text(item.role.label).font(.caption).foregroundStyle(LumaTheme.secondary)
                            }
                            Text((item.source == "home" ? "~/" : "项目 / ") + item.relativePath)
                                .font(.system(size: 11, design: .monospaced)).foregroundStyle(LumaTheme.secondary)
                                .lineLimit(1).truncationMode(.middle).help(item.relativePath)
                        }
                        Spacer()
                        VStack(alignment: .trailing, spacing: 4) {
                            Text((item.complete ? "" : "≥ ") + lumaBytes(item.allocatedBytes)).monospacedDigit()
                            Text(item.state.label).font(.caption2)
                                .foregroundStyle(item.state == .selectable ? LumaTheme.mint : LumaTheme.secondary)
                        }
                        Button {
                            if let base = item.source == "home" ? FileManager.default.homeDirectoryForCurrentUser : workspace {
                                NSWorkspace.shared.activateFileViewerSelecting([base.appendingPathComponent(item.relativePath)])
                            }
                        } label: { Image(systemName: "finder") }.buttonStyle(.plain).help("在 Finder 显示")
                    }.padding(.vertical, 9)
                    if !item.largeFiles.isEmpty, let workspace {
                        DisclosureGroup("该工具目录里的大文件 · \(item.largeFiles.count) 项") {
                            ForEach(item.largeFiles) { file in
                                HStack {
                                    Text(file.path).font(.caption.monospaced()).lineLimit(2).textSelection(.enabled)
                                    Spacer()
                                    Text(lumaBytes(file.allocatedBytes)).font(.caption.monospacedDigit())
                                    Button("在 Finder 显示") {
                                        NSWorkspace.shared.activateFileViewerSelecting([workspace.appendingPathComponent(file.path)])
                                    }
                                }
                            }
                        }.font(.caption).padding(.leading, 28).padding(.bottom, 7)
                    }
                    Divider()
                }
            }
        }
        .padding(20)
        .task {
            product = initialProduct ?? ""
            artifacts = initialRows
            inventory = await Task.detached(priority: .utility) { AgentArtifactScanner().inventory() }.value
            scanned = true
        }
    }

    private func chooseWorkspace() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "检查项目"
        if panel.runModal() == .OK, let url = panel.url { workspace = url; refresh() }
    }

    private func refresh() {
        guard !busy else { return }
        let scanner = AgentArtifactScanner(workspace: workspace)
        busy = true
        Task { @MainActor in
            let (found, rows) = await Task.detached(priority: .utility) { (scanner.inventory(), scanner.artifacts()) }.value
            inventory = found
            artifacts = rows
            scanned = true
            busy = false
        }
    }

}
