import AppKit
import SwiftUI

struct AgentArtifactsView: View {
    @State private var inventory: [AgentInventoryItem] = []
    @State private var artifacts: [AgentArtifact] = []
    @State private var selected = Set<String>()
    @State private var product = ""
    @State private var candidatesOnly = false
    @State private var inventoryOpen = false
    @State private var workspace: URL?
    @State private var busy = false
    @State private var scanned = false
    @State private var receipts: [AgentArtifactReceipt] = []
    @State private var approval: Approval?

    private struct Approval: Identifiable {
        let id = UUID()
        let items: [AgentArtifact]
    }

    private var choices: [AgentArtifact] { artifacts.filter { selected.contains($0.id) } }
    private var visible: [AgentArtifact] {
        artifacts.filter { (product.isEmpty || $0.product == product) && (!candidatesOnly || $0.state == .selectable) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 15) {
                Image(systemName: "externaldrive.badge.person.crop")
                    .font(.system(size: 29, weight: .light)).foregroundStyle(LumaTheme.mint)
                    .frame(width: 56, height: 56).background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 16))
                VStack(alignment: .leading, spacing: 5) {
                    Text("Agent 产物").font(.system(size: 23, weight: .semibold))
                    Text(scanned ? "本机发现 \(inventory.filter(\.detected).count) 款工具，已识别 \(artifacts.count) 处数据" : "检查本机工具写入的缓存、会话和项目文件")
                        .font(.callout).foregroundStyle(LumaTheme.secondary)
                }
                Spacer()
                AgentCleanupHistoryButton { refresh() }.disabled(busy)
                if busy { ProgressView().controlSize(.small) }
                Button { refresh() } label: { Label("扫描", systemImage: "arrow.clockwise") }
                    .buttonStyle(LumaButton(primary: true)).disabled(busy)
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
                Toggle("只看可清理", isOn: $candidatesOnly).toggleStyle(.checkbox)
            }.disabled(busy)
            if let workspace, scanned {
                ProjectSessionFootprintView(root: workspace, locations: artifacts.filter { $0.source != "home" }.map(\.relativePath)).id(workspace.path + artifacts.map(\.signature).joined())
                Text("项目扫描只检查当前文件夹中有明确工具归属的位置。").font(.caption).foregroundStyle(LumaTheme.secondary)
            }
            if scanned && visible.isEmpty {
                Text(candidatesOnly ? "当前筛选下没有可清理的缓存。" : "当前筛选下未发现已知数据位置。")
                    .font(.callout).foregroundStyle(LumaTheme.secondary).padding(.vertical, 8)
            }
            LazyVStack(spacing: 0) {
                ForEach(visible) { item in
                    HStack(spacing: 11) {
                        if item.state == .selectable {
                            Toggle("选择 \(item.relativePath)", isOn: Binding(
                                get: { selected.contains(item.id) },
                                set: { if $0 { selected.insert(item.id) } else { selected.remove(item.id) } }
                            )).labelsHidden().toggleStyle(.checkbox).disabled(busy)
                        } else {
                            Image(systemName: "lock").font(.caption).foregroundStyle(LumaTheme.secondary).frame(width: 16)
                        }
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
            if !choices.isEmpty {
                Button { approval = Approval(items: choices) } label: {
                    Label("核对所选 \(choices.count) 项 · \(lumaBytes(choices.reduce(0) { $0 + $1.allocatedBytes }))", systemImage: "trash")
                }.buttonStyle(LumaButton(primary: true)).disabled(busy)
            }
            ForEach(receipts) { receipt in
                Label(receipt.message + " · " + String(receipt.id.split(separator: "|").last ?? ""),
                      systemImage: receipt.moved ? "checkmark.circle" : "info.circle")
                    .font(.caption).foregroundStyle(receipt.moved ? LumaTheme.mint : LumaTheme.secondary)
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous)
            .fill(LinearGradient(colors: [LumaTheme.mint.opacity(0.075), LumaTheme.panel], startPoint: .topLeading, endPoint: .center)))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(LumaTheme.line))
        .task { if !scanned && !busy { refresh() } }
        .sheet(item: $approval) { plan in
            VStack(alignment: .leading, spacing: 16) {
                Label("核对缓存", systemImage: "trash").font(.title2.weight(.semibold))
                Text("共 \(plan.items.count) 项，\(lumaBytes(plan.items.reduce(0) { $0 + $1.allocatedBytes }))。移动后可在废纸篓找回。")
                    .foregroundStyle(LumaTheme.secondary)
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(plan.items) { row in
                            Text("~/" + row.relativePath).font(.callout.monospaced()).textSelection(.enabled)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 230)
                HStack {
                    Spacer()
                    Button("取消") { approval = nil }.keyboardShortcut(.cancelAction)
                    Button("移入废纸篓") { approval = nil; move(plan.items) }.buttonStyle(LumaButton(primary: true))
                }
            }.padding(23).frame(minWidth: 510)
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
        selected.removeAll()
        busy = true
        Task { @MainActor in
            let (found, rows) = await Task.detached(priority: .utility) { (scanner.inventory(), scanner.artifacts()) }.value
            inventory = found
            artifacts = rows
            scanned = true
            busy = false
        }
    }

    private func move(_ items: [AgentArtifact]) {
        guard !busy else { return }
        busy = true
        let scanner = AgentArtifactScanner()
        Task { @MainActor in
            receipts = await Task.detached(priority: .utility) { scanner.recycle(items) }.value
            busy = false
            refresh()
        }
    }
}
