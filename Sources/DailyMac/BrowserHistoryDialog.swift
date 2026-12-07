import AppKit
import ApplicationServices

enum BrowserHistoryDialog: String, CaseIterable, Identifiable {
    case safari = "Safari", firefox = "Firefox"
    var id: String { rawValue }
    var identifier: String { self == .safari ? "com.apple.Safari" : "org.mozilla.firefox" }
    var instructions: String {
        self == .safari ? "在 Safari 的“历史记录”菜单中选择“清除历史记录…”。" : "在 Firefox 内按 ⇧⌘⌫ 打开清除浏览数据面板。"
    }

    // Only open items that explicitly advertise a further dialog. The browser owns the confirmation.
    func opensDialog(_ title: String) -> Bool {
        let name = title.replacingOccurrences(of: "...", with: "…").trimmingCharacters(in: .whitespacesAndNewlines)
        let supported = self == .safari ? ["Clear History…", "清除历史记录…", "清除歷史記錄…"] :
            ["Clear Recent History…", "Clear browsing data and cookies…", "清除最近的历史记录…", "清除近期歷史記錄…", "清除最近历史…"]
        return supported.contains(name)
    }

    @MainActor func open() async -> String {
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) else { return "未找到 \(rawValue)。" }
        do {
            let app = try await NSWorkspace.shared.openApplication(at: appURL, configuration: .init())
            guard app.bundleIdentifier == identifier else { return instructions }
            guard AXIsProcessTrusted() else { return instructions }
            let pid = app.processIdentifier
            let didOpen = await Task.detached(priority: .userInitiated) {
                let application = AXUIElementCreateApplication(pid)
                AXUIElementSetMessagingTimeout(application, 0.5)
                for _ in 0..<3 {
                    if Self.pressMenu(application, browser: self) { return true }
                    try? await Task.sleep(for: .milliseconds(250))
                }
                return false
            }.value
            return didOpen ? "已打开 \(rawValue) 的历史记录面板。请在浏览器内选择范围并确认。" : instructions
        } catch { return error.localizedDescription }
    }

    private static func pressMenu(_ app: AXUIElement, browser: Self) -> Bool {
        func attribute(_ item: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(item, name as CFString, &value) == .success else { return nil }
            return value
        }
        func children(_ item: AXUIElement) -> [AXUIElement] { attribute(item, kAXChildrenAttribute) as? [AXUIElement] ?? [] }
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return false }
        for menu in children(bar as! AXUIElement) {
            guard let name = attribute(menu, kAXTitleAttribute) as? String, ["History", "历史记录", "歷史記錄", "歷史"].contains(name) else { continue }
            for submenu in children(menu) {
                for entry in children(submenu) {
                    guard let title = attribute(entry, kAXTitleAttribute) as? String, browser.opensDialog(title),
                          attribute(entry, kAXEnabledAttribute) as? Bool == true else { continue }
                    return AXUIElementPerformAction(entry, kAXPressAction as CFString) == .success
                }
            }
        }
        return false
    }
}
