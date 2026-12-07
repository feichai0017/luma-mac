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
            previewLedger:UsageLedger(home:FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString), environment:[:]),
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
        func find(in roots: [AnyObject], matching predicate: (AnyObject) -> Bool) -> AnyObject? {
            var pending = roots
            var visited = Set<ObjectIdentifier>()
            while let item = pending.popLast() {
                guard visited.insert(ObjectIdentifier(item)).inserted else { continue }
                if predicate(item) { return item }
                if let children = item.accessibilityChildren?() as? [NSObject] {
                    pending.append(contentsOf:children)
                }
            }
            return nil
        }
        func control(_ identifier: String) -> AnyObject? {
            find(in: [window] + window.sheets) { $0.accessibilityIdentifier?() == identifier }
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
        guard click("workspace.overview"), waitFor({ control("overview.disk.mode") != nil }),
              let picker = control("overview.disk.mode") else {
            return fail("The overview's disk controls did not appear")
        }
        let used = find(in:[picker]) { element in
            element.accessibilityLabel?() == "已用空间" || element.accessibilityTitle?() == "已用空间"
        }
        guard let used else { return fail("The used-space segment is unavailable") }
        // NSSegmentedControl can perform the selection while returning false for AXPress.
        _ = used.accessibilityPerformPress?()
        guard waitFor({
            guard let reading = control("overview.disk.value") as? NSObject,
                  reading.responds(to:NSSelectorFromString("accessibilityValue")) else { return false }
            return (reading.value(forKey:"accessibilityValue") as? String)?.hasPrefix("已用空间") == true
        }) else { return fail("Choosing used space did not update the disk reading") }
        for (page, target) in [("growth", "growth.addProject"), ("recovery", "recovery.refresh"), ("projectCosts", "projectCosts.refresh")] {
            let shortcut = "overview.shortcut." + page
            guard waitFor({ control(shortcut) != nil }), click(shortcut), waitFor({ control(target) != nil }),
                  visibleWindows() == originalWindows, click("workspace.overview") else {
                return fail("The overview could not open workspace " + page)
            }
        }
        NotificationCenter.default.post(name: .lumaOpenTool, object: "folder-space")
        guard waitFor({ control("folderSpace.choose") != nil }) else { return fail("The folder breakdown did not load") }
        NotificationCenter.default.post(name: .lumaOpenTool, object: "desktop-rollback")
        guard waitFor({ control("desktop.restore.panel") != nil }) else { return fail("The Desktop restore panel did not load") }
        for (page, entry, panel) in [("sessions", "sessions.history.open", "sessions.history.enable"),
                                     ("accounts", "accounts.defaultClients", "defaultClients.client")] {
            guard click("workspace." + page), waitFor({ control(entry) != nil }), click(entry),
                  waitFor({ control(panel) != nil }), visibleWindows() == originalWindows else {
                return fail("Could not open " + entry + " in the original window")
            }
        }
        window.makeKeyAndOrderFront(nil)
        guard click("workspace.search"), waitFor({ control("workspace.search.field") != nil }),
              let sheet = window.sheets.first,
              waitFor({ sheet.firstResponder is NSTextView }),
              let editor = sheet.firstResponder as? NSTextView else {
            return fail("Search did not focus its text field")
        }
        editor.insertText("重复文件", replacementRange:editor.selectedRange())
        let match = "workspace.search.tool.duplicates"
        guard waitFor({ control(match) != nil }), click(match), waitFor({
            window.sheets.isEmpty && navigation.route == route && control(choose) != nil
        }), visibleWindows() == originalWindows else { return fail("Searching for a tool did not open its controls in the host window") }
        print("PASS: full-history search, default accounts, Desktop recovery, disk breakdown, project shortcuts, catalog and search opened the real duplicate finder in one window, Back preserved filters, and the disk view switched to used capacity")
        return true
    }
}
