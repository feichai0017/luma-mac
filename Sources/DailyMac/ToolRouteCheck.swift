import AppKit
import PureMacKit
import SwiftUI

enum ToolEntry {
    static func route(_ url: URL) -> String? {
        if MaintenanceReviewLink(url: url) != nil { return "agent-review" }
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
        let fixtureID = UUID().uuidString
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("luma-navigation-" + fixtureID)
        let fixturePaths = [".claude/cache", "Library/Caches/pip"]
        defer { try? FileManager.default.removeItem(at: fixture) }
        do {
            let profile = fixture.appendingPathComponent(".claude/projects/sample")
            try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
            let turn: [String: Any] = [
                "type": "assistant", "timestamp": ISO8601DateFormatter().string(from: Date()),
                "message": ["id": "calendar-ui-example", "model": "sample-daily-model",
                            "usage": ["input_tokens": 17, "output_tokens": 9, "cache_read_input_tokens": 8, "cache_creation_input_tokens": 4]]
            ]
            try JSONSerialization.data(withJSONObject: turn).write(to: profile.appendingPathComponent("sample.jsonl"))
            for path in fixturePaths {
                let folder = fixture.appendingPathComponent(path)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(repeating: 1, count: 8192).write(to: folder.appendingPathComponent("sample"))
            }
        } catch { return false }
        let engine = MacEngine(home: fixture)
        let suite = "org.lumaworkbench.NavigationCheck." + fixtureID
        guard let defaults = UserDefaults(suiteName: suite) else { return false }
        defer { defaults.removePersistentDomain(forName: suite) }
        let navigation = ToolLibraryNavigation()
        let window = NSWindow(contentRect:NSRect(x:0,y:0,width:1110,height:740),
                              styleMask:[.titled,.closable,.resizable], backing:.buffered, defer:false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView:RootView(initialPage:.tools,engine:engine,
            previewLedger:UsageLedger(home:fixture, environment:[:]),
            toolNavigation:navigation).defaultAppStorage(defaults).preferredColorScheme(.dark))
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
        func sendHistoryKey(forward: Bool) {
            let key = forward ? "\u{f703}" : "\u{f702}"
            let flags: NSEvent.ModifierFlags = [.command, .option, .numericPad, .function]
            if let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                    characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: forward ? 124 : 123) {
                app.sendEvent(event)
            }
        }
        guard let url = URL(string:"luma-workbench-tool://duplicates"), let route = ToolEntry.route(url),
              ["https://duplicates", "luma-workbench-tool://unknown", "luma-workbench-tool://someone@duplicates",
               "luma-workbench-tool://duplicates/?action=delete", "luma-workbench-tool://duplicates/file"].allSatisfy({
                URL(string:$0).flatMap(ToolEntry.route) == nil
              }), PureMacToolSession.routes.allSatisfy({ MacTool.named($0) != nil })
        else { return fail("Tool link validation failed") }

        let calendarAddress = AgentCalendarLink.address("2024-02-29")
        guard let calendarURL = URL(string: calendarAddress), AgentCalendarLink(url: calendarURL) != nil,
              [calendarAddress + "&action=delete", calendarAddress + "#fragment",
               AgentCalendarLink.address("2023-02-29")].allSatisfy({
                  guard let url = URL(string: $0) else { return true }
                  return AgentCalendarLink(url: url) == nil
              }) else { return fail("Calendar link validation failed") }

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
        defaults.set("care,storage,accounts", forKey: "workspace.overview.shortcuts")
        guard waitFor({ control("overview.shortcut.care") != nil && control("overview.shortcut.accounts") != nil }) else {
            return fail("Saved shortcuts were not restored from isolated preferences")
        }
        defaults.removeObject(forKey: "workspace.overview.shortcuts")
        guard waitFor({ control("overview.shortcut.growth") != nil }) else { return fail("Default shortcuts did not return") }
        window.makeKeyAndOrderFront(nil)
        sendHistoryKey(forward: false)
        guard waitFor({ control(choose) != nil }) else { return fail("Option-Command-Left did not go back") }
        sendHistoryKey(forward: true)
        guard waitFor({ control("overview.disk.mode") != nil }) else { return fail("Option-Command-Right did not go forward") }
        guard control("overview.shortcuts.edit") != nil,
              click("workspace.back"), waitFor({ navigation.route == route && control(choose) != nil }),
              click("workspace.forward"), waitFor({ control("overview.disk.mode") != nil }),
              click("overview.recent"), waitFor({ control("activity.refresh") != nil }),
              click("workspace.back"), waitFor({ control("overview.scan.action") != nil }) else {
            return fail("Workspace history did not restore the overview and its scan history")
        }
        guard click("overview.scan.action"), waitFor({ engine.lastScan != nil }),
              click("overview.recent") else { return fail("The overview did not open the completed scan") }
        let agentRow = "storage.inspect." + fixturePaths[0]
        let developerRow = "storage.inspect." + fixturePaths[1]
        guard waitFor({ !engine.isScanning && control(agentRow) != nil && control(developerRow) != nil }),
              click("storage.mix.agents"), waitFor({ control(agentRow) != nil && control(developerRow) == nil }),
              click("storage.mix.developer"), waitFor({ control(agentRow) == nil && control(developerRow) != nil }),
              click("storage.mix.developer"), waitFor({ control(agentRow) != nil && control(developerRow) != nil }),
              click("workspace.overview") else { return fail("The storage mix did not filter and reset real scan results") }
        for (page, target) in [("growth", "growth.addProject"), ("recovery", "recovery.refresh"), ("projectCosts", "projectCosts.refresh")] {
            let shortcut = "overview.shortcut." + page
            guard waitFor({ control(shortcut) != nil }), click(shortcut), waitFor({ control(target) != nil }),
                  visibleWindows() == originalWindows, click("workspace.overview") else {
                return fail("The overview could not open workspace " + page)
            }
        }
        let currentDay = Calendar.current.component(.day, from: Date())
        guard waitFor({ control("calendar.detail.harness") != nil }), click("calendar.previous"),
              waitFor({ control("calendar.next")?.isAccessibilityEnabled?() == true }), click("calendar.day.2"),
              waitFor({ control("calendar.detail.antigravity") != nil }), click("calendar.today"),
              waitFor({ control("calendar.day." + String(currentDay)) != nil && control("calendar.next")?.isAccessibilityEnabled?() == false })
        else { return fail("Calendar month and day navigation failed") }
        window.setContentSize(NSSize(width: 910, height: 740))
        guard click("calendar.mode.heat"), waitFor({ control("calendar.heat.day.181") != nil })
        else { return fail("Could not open 26 weeks of activity") }
        guard click("calendar.heat.day.0"), waitFor({ control("calendar.detail.claude") != nil }),
              click("calendar.heat.day.181"), waitFor({ control("calendar.detail.claude")?.accessibilityLabel?()?.contains("38") == true })
        else { return fail("Could not select the first and last heatmap dates") }
        guard click("calendar.detail.claude") else { return fail("The day source did not open its model table") }
        guard waitFor({ control("calendar.models.row") != nil })
        else { return fail("No daily model table row; observed " + (control("calendar.detail.claude")?.accessibilityLabel?() ?? "")) }
        guard control("calendar.models.row")?.accessibilityLabel?()?.contains("sample-daily-model") == true
        else { return fail("Unexpected daily model " + (control("calendar.models.row")?.accessibilityLabel?() ?? "")) }
        window.setContentSize(NSSize(width: 1110, height: 740))
        guard click("calendar.models.close"), click("calendar.mode.month"), waitFor({ control("calendar.day." + String(currentDay)) != nil }),
              click("calendar.trends"), waitFor({ control("studio.usage.source") != nil })
        else { return fail("Closing daily model details or opening recent usage failed") }
        let calendar = Calendar.current
        let firstOfMonth = calendar.dateInterval(of: .month, for: Date())!.start
        let requestedDay = calendar.date(byAdding: .day, value: -2, to: firstOfMonth)!
        func selectedDateLabel() -> String? {
            guard let date = control("calendar.detail.date") as? NSObject else { return nil }
            return ["accessibilityLabel", "accessibilityValue", "accessibilityTitle"].compactMap { key -> String? in
                guard date.responds(to: NSSelectorFromString(key)) else { return nil }
                return date.value(forKey: key) as? String
            }.first(where: { !$0.isEmpty })
        }
        func openRequestedDay() {
            NotificationCenter.default.post(name: .lumaOpenPage, object: requestedDay)
        }
        openRequestedDay()
        guard waitFor({ control("calendar.detail.harness") != nil && control("calendar.today")?.isAccessibilityEnabled?() == true })
        else { return fail("Calendar link did not open its past month") }
        guard let originalLabel = selectedDateLabel(), click("calendar.day.1"),
              waitFor({ selectedDateLabel() != originalLabel }) else { return fail("The selected date did not change when picking a day") }
        openRequestedDay()
        guard waitFor({ selectedDateLabel() == originalLabel && control("calendar.detail.codex") != nil }) else {
            return fail("Reopening the same calendar link did not restore its selected day")
        }
        guard click("workspace.agents"), waitFor({ control("studio.usage.refresh") != nil }),
              control("studio.openArtifacts") != nil, let dimension = control("studio.dimension"),
              let calls = find(in: [dimension], matching: {
                  $0.accessibilityLabel?() == "工具调用" || $0.accessibilityTitle?() == "工具调用"
              }) else { return fail("The AI workspace header and analysis selector are inaccessible") }
        _ = calls.accessibilityPerformPress?()
        guard waitFor({ control("studio.calls.refresh") != nil }), visibleWindows() == originalWindows else {
            return fail("The AI workspace did not switch to tool calls in the same window")
        }
        NotificationCenter.default.post(name: .lumaOpenTool, object: "activity")
        guard waitFor({ control("activity.refresh") != nil }) else { return fail("Activity timeline did not load") }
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
        let clientIDs = ["codex", "claude", "opencode", "antigravity", "harness"]
        func showsClientList() -> Bool {
            control("discovery.panel") != nil && clientIDs.allSatisfy { control("discovery.choose." + $0) != nil }
        }
        func expand(_ title: String, id: String, content: String) -> Bool {
            if control(content) != nil { return true }
            let disclosure = find(in: [window]) {
                $0.accessibilityRole?() == .disclosureTriangle && ($0.accessibilityLabel?() == title || $0.accessibilityTitle?() == title)
            } ?? control(id)
            _ = disclosure?.accessibilityPerformPress?()
            return waitFor { control(content) != nil }
        }
        guard click("workspace.accounts"), waitFor({ control("accounts.autoSetup") != nil }),
              expand("本机 Agent 账号与用量", id: "accounts.usage.identities", content: "accounts.usage.client"),
              control("accounts.usage.period") != nil else {
            return fail("The account usage panel is missing its client or time period selector")
        }
        guard click("accounts.autoSetup"), waitFor(showsClientList) else {
            return fail("The account page did not open all five automatic connection switches")
        }
        guard control("setup.tab.harness") == nil, control("setup.tab.accounts") == nil,
              control("autoSetup.accounts.detect") == nil else {
            return fail("The client list still exposes a second enrollment flow")
        }
        guard click("setup.tab.mcp"), waitFor({ control("agentSetup.mcp.refresh") != nil }) else {
            return fail("Harness Web settings are missing from MCP tools")
        }
        guard expand("Harness Web", id: "setup.harness.options", content: "setup.harness.panel") else {
            return fail("Harness Web settings did not expand")
        }
        guard click("setup.tab.models"), waitFor({ control("agentSetup.localModels") != nil }) else {
            return fail("The local models tab did not open")
        }
        guard click("workspace.connect"), waitFor(showsClientList), visibleWindows() == originalWindows else {
            return fail("Agent Connect did not open the same five switches in the original window")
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
        guard click("tool.back"), waitFor({ navigation.route == nil }) else { return fail("Could not return to the tool catalog") }
        navigation.query = "Claude Science"
        navigation.category = "开发"
        guard waitFor({ control("tool.open.claude-science") != nil }), click("tool.open.claude-science"),
              waitFor({ navigation.route == "claude-science" && control("science.workspace") != nil &&
                        control("science.question") != nil && control("science.send") != nil }),
              visibleWindows() == originalWindows, control("science.send")?.isAccessibilityEnabled?() == false
        else { return fail("The research tool did not open its native editor in the existing window") }
        for (route, identifier) in [("archived-sessions", "archives.scan"), ("git-worktrees", "worktrees.choose"), ("agent-runtime", "runtime.title"), ("agent-review", "review.refresh")] {
            NotificationCenter.default.post(name: .lumaOpenTool, object: route)
            guard waitFor({ navigation.route == route && control(identifier) != nil }) else {
                return fail("Could not reach " + route)
            }
        }
        let stale = MaintenanceReviewLink(product: "codex", revision: String(repeating: "0", count: 64))
        guard let url = URL(string: stale.address), MaintenanceReviewLink(url: url) == stale, ToolEntry.route(url) == "agent-review",
              ["&product=claude", "&action=delete", "#file"].allSatisfy({ URL(string: stale.address + $0).flatMap(ToolEntry.route) == nil }),
              ["unknown", ""].allSatisfy({ URL(string: stale.address.replacingOccurrences(of: "product=codex", with: "product=" + $0)).flatMap(ToolEntry.route) == nil })
        else { return fail("Agent link lost its scope or accepted invalid fields") }
        NotificationCenter.default.post(name: .lumaOpenTool, object: stale)
        guard waitFor({ control("review.acceptCurrent") != nil }), click("review.acceptCurrent"),
              waitFor({ control("review.acceptCurrent") == nil }), click("review.locations"),
              waitFor({ control("review.locations.done") != nil }), click("review.locations.done"),
              waitFor({ window.sheets.isEmpty && control("review.summary") != nil }),
              click("workspace.sessions"), waitFor({ control("sessions.archives") != nil }), click("sessions.archives"),
              waitFor({ control("archives.scan") != nil }), visibleWindows() == originalWindows else {
            return fail("Scoped cache review, read-only locations or session archives did not complete in the same window")
        }
        print("PASS: native workspace history, editable shortcuts, cache mix filters, disk gauge, activity, full-history sessions, account switch, Desktop recovery, tool search, Claude Science workspace, maintenance review, runtime and worktree routes")
        return true
    }
}
