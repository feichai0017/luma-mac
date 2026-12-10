import SwiftUI
import AppKit

struct ClaudeScienceMigrationView: View {
    let previewNotebook: () -> Void
    @State private var expanded = false
    @State private var desktop: ClaudeScienceMigration.Desktop?
    @State private var customFolder: URL?
    @State private var note = ""
    @State private var revision = 0
    private var folder: URL? { customFolder ?? desktop?.orgs }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                VStack(alignment: .leading, spacing: 9) {
                    Text("1. 确认旧版的远程任务已完成。若要保留手写 Notebook 单元，请先在原应用各会话中导出 .ipynb，再用 ⌘Q 退出旧版。")
                    Button("预览已导出的 Notebook…", action: previewNotebook)
                        .buttonStyle(.link).accessibilityIdentifier("science.migration.notebook")
                    HStack {
                        Text(desktop.map { $0.app == nil ? "未找到已签名的独立应用" : ($0.running ? "独立应用正在运行" : "已安装独立应用") } ?? "正在检查独立应用…")
                            .accessibilityIdentifier("science.migration.desktop")
                        Button("刷新") { revision += 1 }.buttonStyle(.link)
                        if let app = desktop?.app {
                            Button("打开旧版应用") {
                                Task {
                                    let valid = await Task.detached { ClaudeScienceMigration.signedScience(app) }.value
                                    if valid {
                                        do { _ = try await NSWorkspace.shared.openApplication(at: app, configuration: .init()) }
                                        catch { note = "系统未能打开旧版应用。" }
                                    } else { note = "无法再次核实旧版应用的签名，请刷新。" }
                                }
                            }.buttonStyle(.link)
                        }
                    }
                    Text("2. 在迁移网页确认目标账号和组织，选择 orgs 文件夹，再逐项选择项目。该步骤会上传副本，本机原件仍保留。")
                    HStack {
                        if let folder {
                            Button("在 Finder 显示 orgs") {
                                if let verified = ClaudeScienceMigration.projectFolder(folder) { NSWorkspace.shared.activateFileViewerSelecting([verified]) }
                                else { note = "目录已移动或不可用，请重新选择。"; customFolder = nil; revision += 1 }
                            }.buttonStyle(.link).help(folder.path)
                        } else if desktop != nil {
                            Text("默认位置未找到可读的 orgs 目录").foregroundStyle(.secondary)
                        }
                        Button("选择数据目录…") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false; panel.canChooseDirectories = true
                            panel.resolvesAliases = false; panel.showsHiddenFiles = true
                            guard panel.runModal() == .OK, let picked = panel.url else { return }
                            if let resolved = ClaudeScienceMigration.projectFolder(picked) { customFolder = resolved; note = "" }
                            else { note = "请选择可读的 orgs 目录或其上一级目录。符号链接不可用。" }
                        }.buttonStyle(.link)
                    }
                    Text("3. 在 Claude 中检查迁移报告，按需重新连接远程计算、存储和连接器。之后在旧版所做的修改不会自动同步。")
                    HStack {
                        Link("前往官方迁移", destination: ClaudeScienceMigration.transfer).accessibilityIdentifier("science.migration.transfer")
                        Link("查看迁移范围", destination: ClaudeScienceMigration.guide)
                    }
                    if !note.isEmpty { Text(note).foregroundStyle(LumaTheme.warm) }
                }
                .font(.callout).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 7)
                .task(id: revision) {
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    let roots = [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")]
                    let active = NSWorkspace.shared.runningApplications.compactMap(\.bundleURL)
                    let checked = await Task.detached { ClaudeScienceMigration.inspect(home: home, applications: roots, running: active) }.value
                    if !Task.isCancelled { desktop = checked }
                }
            }
        } label: {
            Text("旧版 Claude Science 与资料迁移")
        }
    }
}
