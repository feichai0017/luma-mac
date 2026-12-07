import AppKit
import PureMacKit
import SwiftUI

enum ToolEntry {
    static func route(_ url: URL) -> String? {
        guard url.scheme?.lowercased() == "luma-workbench-tool",
              let route = url.host?.lowercased(), MacTool.named(route) != nil else { return nil }
        let canonical = "luma-workbench-tool://" + route
        let address = url.absoluteString.lowercased()
        return address == canonical || address == canonical + "/" ? route : nil
    }
}

@MainActor
enum ToolRouteCheck {
    static func run() -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        app.accessibilitySetValue(true, forAttribute:NSAccessibility.Attribute(rawValue:"AXEnhancedUserInterface"))
        let navigation = ToolLibraryNavigation()
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1110,height:740),
                              styleMask:[.titled,.closable,.resizable], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView:RootView(initialPage:.tools,engine:MacEngine(),
            toolNavigation:navigation).preferredColorScheme(.dark))
        window.orderFront(nil)
        defer { window.close() }
        func waitFor(_ predicate: () -> Bool) -> Bool {
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            repeat {
                RunLoop.main.run(until:Date(timeIntervalSinceNow:0.04))
                if predicate() { return true }
            } while ProcessInfo.processInfo.systemUptime < deadline
            return false
        }
        func fail(_ reason: String) -> Bool {
            FileHandle.standardError.write(Data((reason + "\n").utf8))
            return false
        }
        func control(_ identifier: String) -> AnyObject? {
            var pending: [AnyObject] = [window]
            var visited = Set<ObjectIdentifier>()
            while let item = pending.popLast() {
                guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
                if item.accessibilityIdentifier?() == identifier { return item }
                if let children = item.accessibilityChildren?() as? [NSObject] {
                    pending.append(contentsOf:children)
                }
            }
            return nil
        }
        func click(_ identifier: String) -> Bool {
            control(identifier)?.accessibilityPerformPress?() == true
        }
        guard let url = URL(string:"luma-workbench-tool://duplicates"), let route = ToolEntry.route(url),
              ["https://duplicates", "luma-workbench-tool://unknown", "luma-workbench-tool://someone@duplicates",
               "luma-workbench-tool://duplicates/?action=delete", "luma-workbench-tool://duplicates/file"].allSatisfy({
                URL(string:$0).flatMap(ToolEntry.route) == nil
              }), PureMacToolSession.routes.allSatisfy({ MacTool.named($0) != nil })
        else { return fail("Tool link validation failed") }

        navigation.query = "重复"
        navigation.category = "存储"
        let card = "tool.open.duplicates"
        let choose = "puremac.duplicates.chooseFolder"
        guard waitFor({ window.isVisible && control(card) != nil }) else { return fail("The duplicate finder card did not appear") }
        func visibleWindows() -> Set<Int> {
            Set(app.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.map(\.windowNumber))
        }
        let originalWindows = visibleWindows()
        guard click(card), waitFor({ navigation.route == route && control(choose) != nil }),
              visibleWindows() == originalWindows else {
            return fail("The catalog card did not open the real duplicate finder in the host window")
        }
        guard click("tool.back"), waitFor({ navigation.route == nil && control(card) != nil }),
              navigation.query == "重复", navigation.category == "存储" else {
            return fail("The back button did not restore the filtered catalog")
        }
        NotificationCenter.default.post(name:.lumaOpenTool,object:route)
        guard waitFor({ navigation.route == route && control(choose) != nil }), visibleWindows() == originalWindows else {
            return fail("The tool link did not reuse the existing window")
        }
        print("PASS: pressed the catalog card and Back, found the real duplicate finder's folder picker, preserved filters, and reopened the tool link in the same window")
        return true
    }
}
