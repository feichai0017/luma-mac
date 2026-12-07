import SwiftUI
import AppKit

struct BrowserWorkbench: View {
    @State private var message: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("浏览器管理", systemImage: "macwindow").font(.title2.bold())
            Text("栖光的 Chromium 扩展可让后台标签页休眠，并清除所选时间段的缓存、历史记录或 Cookie。所有操作都在当前浏览器配置中完成。")
                .foregroundStyle(LumaTheme.secondary)
            GroupBox("加载开源扩展") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("1. 将扩展导出到你准备长期保留的文件夹。")
                    Text("2. 在 Chrome 或兼容浏览器的「管理扩展程序」页打开开发者模式。")
                    Text("3. 选择「加载已解压的扩展程序」，选中刚导出的 Luma-Browser 文件夹。")
                    Button("导出扩展…") { export() }.buttonStyle(LumaButton(primary: true))
                }.frame(maxWidth:.infinity, alignment: .leading).padding(8)
            }
            if let message { Text(message).font(.callout).textSelection(.enabled) }
        }
    }
    private func export() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.allowsMultipleSelection = false
        panel.prompt = "导出到这里"
        guard panel.runModal() == .OK, let parent = panel.url else { return }
        guard let source = Bundle.main.url(forResource: "BrowserExtension", withExtension: nil)
                ?? Bundle.module.url(forResource: "BrowserExtension", withExtension: nil) else {
            message = "扩展资源缺失，请使用完整应用包。"; return
        }
        let target = parent.appendingPathComponent("Luma-Browser", isDirectory: true)
        do {
            try FileManager.default.copyItem(at: source, to: target)
            message = "已导出到 " + target.path
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch { message = error.localizedDescription }
    }
}
