import SwiftUI
import AppKit

struct BrowserWorkbench: View {
    @State private var message: String?
    @State private var firefox = false
    @State private var opening = false
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("浏览器管理", systemImage: "macwindow").font(.title2.bold())
            GroupBox("清除历史记录") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("在浏览器中选择时间范围并确认。Safari 开启 iCloud 同步时，其他设备的历史记录也可能被清除。")
                    HStack { ForEach(BrowserHistoryDialog.allCases) { browser in
                        Button("在 \(browser.rawValue) 中打开…") {
                            opening = true
                            Task { message = await browser.open(); opening = false }
                        }.disabled(opening)
                    } }
                    if !AXIsProcessTrusted() { Text("授权栖光使用辅助功能后，可直接打开支持的中英文清理菜单。也可以在浏览器中手动操作。").font(.caption) }
                }.frame(maxWidth:.infinity, alignment:.leading).padding(8)
            }
            GroupBox("标签休眠与浏览数据扩展") {
                VStack(alignment: .leading, spacing: 10) {
                    Picker("浏览器", selection: $firefox) { Text("Chromium").tag(false); Text("Firefox").tag(true) }.pickerStyle(.segmented)
                    Text(firefox ? "在 Firefox 打开 about:debugging#/runtime/this-firefox，选择“临时载入附加组件”，打开导出目录的 manifest.json。临时扩展在重启后需要重新加载。" : "在浏览器的“管理扩展程序”页开启开发者模式，选择“加载已解压的扩展程序”，选中导出的目录。")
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
                ?? Bundle.module.url(forResource: "BrowserExtension", withExtension: nil) else { message = "扩展资源缺失，请使用完整应用包。"; return }
        let target = parent.appendingPathComponent(firefox ? "Luma-Firefox" : "Luma-Browser", isDirectory: true)
        let stage = parent.appendingPathComponent(".luma-export-" + UUID().uuidString, isDirectory: true)
        do {
            try FileManager.default.copyItem(at: source, to: stage)
            defer { try? FileManager.default.removeItem(at: stage) }
            if firefox {
                let manifest = stage.appendingPathComponent("manifest.json")
                guard var object = try JSONSerialization.jsonObject(with: Data(contentsOf: manifest)) as? [String:Any] else { throw CocoaError(.fileReadCorruptFile) }
                object["browser_specific_settings"] = ["gecko": ["id": "browser@luma-mac.local", "strict_min_version": "140.0", "data_collection_permissions": ["required": ["none"]]]] as [String:Any]
                try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted,.sortedKeys]).write(to: manifest, options: .atomic)
            }
            try FileManager.default.moveItem(at: stage, to: target)
            message = "已导出到 " + target.path
            NSWorkspace.shared.activateFileViewerSelecting([target])
        } catch { message = error.localizedDescription }
    }
}
