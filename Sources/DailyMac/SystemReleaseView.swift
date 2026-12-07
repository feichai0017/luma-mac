import SwiftUI
import AppKit

struct SystemReleaseView: View {
    @State private var checking = false
    @State private var status: String?
    @State private var page: URL?
    private let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? ""
    var body: some View {
        GroupBox("栖光版本与命令行") {
            VStack(alignment:.leading,spacing:8) {
                HStack {
                    Text(version.isEmpty ? "栖光开发构建" : "栖光 \(version)").font(.headline)
                    Spacer()
                    Button(checking ? "正在检查…" : "检查栖光更新") { check() }.disabled(checking)
                    if let page { Link("下载发行版",destination:page) }
                }
                if let status { Text(status).font(.caption) }
                Divider()
                HStack {
                    Label("PureMac 终端工具箱",systemImage:"terminal").font(.subheadline.bold())
                    Spacer()
                    Button("打开交互终端…") {
                        guard let url = SystemToolCLI.location else { return }
                        Task { if !(await SessionTerminal.launch(command:SessionTerminal.shellQuoted(url.path))) { status = "未能打开终端，可通过 Luma toolbox 启动。" } }
                    }.disabled(SystemToolCLI.location == nil)
                }
                Text("用方向键审阅缓存、项目产物及磁盘占用。运行 Luma toolbox --help 可查看批处理命令。").font(.caption).foregroundStyle(.secondary)
            }.padding(7)
        }
    }
    private func check() {
        checking = true; page = nil; status = nil
        Task { @MainActor in
            defer { checking = false }
            do {
                let release = try await SystemRelease.latest()
                if let installed = NumericBuild(version), let latest = NumericBuild(release.version), latest <= installed { status = "当前版本已是最新。" }
                else { status = "GitHub 稳定发行版 · " + release.version; page = release.page }
            } catch { status = "检查失败：" + error.localizedDescription }
        }
    }
}
