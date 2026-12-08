import AppKit
import Carbon
import Combine
import SwiftUI
import PureMacKit

@MainActor
final class MenuDesktop: NSObject, NSApplicationDelegate, NSWindowDelegate, NSPopoverDelegate {
    private let engine = MacEngine()
    private let toolNavigation = ToolLibraryNavigation()
    private var didLaunch = false
    private var requestedTool: String?
    private var requestedCalendarDate: Date?
    private var uninstallCandidate: URL?
    private let telemetry = MenuTelemetry()
    private let popover = NSPopover()
    private var pinnedAccounts: AccountStatusItems?
    private var discoveryBadge: AnyCancellable?
    private var item: NSStatusItem?
    private var window: NSWindow?
    private let checkLifecycle: Bool

    init(checkLifecycle: Bool) {
        self.checkLifecycle = checkLifecycle
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        makeMainMenu()
        if !checkLifecycle {
            ToolboxPreferences.migrate()
            PureMacToolSession.shared.startScheduledWorkIfEnabled()
            NSApp.servicesProvider = self
            NSUpdateDynamicServices()
            DownloadProtection.shared.restore()
            LaunchItemWatch.shared.restore()
            AccountMonitor.shared.start()
            LocalGatewayModel.shared.restoreIfEnabled()
            SystemProtection.shared.restoreMonitoring()
            MacHealthMonitor.shared.restore()
            GrowthMonitor.shared.start()
            MaintenanceSchedule.shared.start(heartbeat: GrowthMonitor.shared.$busy)
            SessionHistoryController.shared.finishPendingRemoval()
            pinnedAccounts = AccountStatusItems(book: .shared) { [weak self] in
                self?.showMainWindow()
                DispatchQueue.main.async { NotificationCenter.default.post(name: .lumaOpenPage, object: LumaPage.accounts.rawValue) }
            }
        }
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item = statusItem
        if let button = statusItem.button {
            let icon = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "栖光菜单栏")
            icon?.isTemplate = true
            button.image = icon
            button.toolTip = "栖光 · 本机概览"
            button.setAccessibilityLabel("栖光菜单栏")
            button.target = self
            button.action = #selector(togglePanel)
        }
        if !checkLifecycle {
            let discovery = AgentDiscoveryMonitor.shared
            let workspace = NSWorkspace.shared.notificationCenter
            workspace.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
            workspace.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
            discoveryBadge = discovery.$preferences.combineLatest(discovery.$newClients)
                .map { preferences, notices in preferences.enabled && preferences.discoverNew ? notices.count : 0 }
                .removeDuplicates()
                .sink { [weak self] in self?.showDiscoveryCount($0) }
            discovery.start()
        }
        popover.behavior = .transient
        popover.delegate = self
        popover.appearance = NSAppearance(named: .darkAqua)
        let panel = MenuPanel(engine: engine, telemetry: telemetry,
                              openWindow: { [weak self] in self?.showMainWindow() },
                              quit: { NSApp.terminate(nil) }, openReview: { [weak self] in self?.showTool("agent-review") }, openHealth: { [weak self] in self?.showTool("health") })
        let controller = NSHostingController(rootView: panel)
        controller.sizingOptions = [.preferredContentSize]
        popover.contentViewController = controller

        let event = NSAppleEventManager.shared().currentAppleEvent
        let loginItem = event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
        didLaunch = true
        if let date = requestedCalendarDate {
            showCalendar(date)
        } else if let tool = requestedTool {
            showTool(tool, review: toolNavigation.reviewLink)
        } else if let flag = CommandLine.arguments.firstIndex(of:"--luma-section"),
                  CommandLine.arguments.indices.contains(flag+1), MacTool.named(CommandLine.arguments[flag+1]) != nil {
            showTool(CommandLine.arguments[flag+1])
        } else if loginItem || CommandLine.arguments.dropFirst().elementsEqual(["--menu-only"]) {
            NSApp.setActivationPolicy(.accessory)
        } else {
            showMainWindow()
        }
        if checkLifecycle {
            // The system menu extra gets its host window after launch finishes.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { self.exerciseLifecycle() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        if !checkLifecycle {
            NSWorkspace.shared.notificationCenter.removeObserver(self)
            MaintenanceSchedule.shared.stop()
            AgentDiscoveryMonitor.shared.stop()
            discoveryBadge = nil
            DownloadProtection.shared.disable(persist:false)
        }
    }

    @objc private func willSleep(_ notification: Notification) {
        MaintenanceSchedule.shared.sleep()
        AgentDiscoveryMonitor.shared.sleep()
    }
    @objc private func didWake(_ notification: Notification) {
        MaintenanceSchedule.shared.wake()
        AgentDiscoveryMonitor.shared.wake()
    }

    private func showDiscoveryCount(_ count: Int) {
        guard let item, let button = item.button else { return }
        item.length = count == 0 ? NSStatusItem.squareLength : NSStatusItem.variableLength
        button.imagePosition = count == 0 ? .imageOnly : .imageLeading
        button.title = count == 0 ? "" : String(count)
        let detail = count == 0 ? "栖光 · 本机概览" : "栖光 · 新发现 \(count) 个 Agent"
        button.toolTip = detail
        button.setAccessibilityLabel(detail)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showMainWindow()
        return false
    }

    func windowWillClose(_ notification: Notification) {
        if notification.object as? NSWindow === window {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    func application(_ application:NSApplication, open urls:[URL]) {
        for url in urls {
            if let calendar = AgentCalendarLink(url: url) { showCalendar(calendar.date); return }
            guard let route = ToolEntry.route(url) else { continue }
            showTool(route, review: MaintenanceReviewLink(url: url))
            return
        }
    }

    @objc func uninstallApp(_ pasteboard:NSPasteboard, userData:String?,
                            error:AutoreleasingUnsafeMutablePointer<NSString>?) {
        let apps = pasteboard.readObjects(forClasses:[NSURL.self],options:[.urlReadingFileURLsOnly:true]) as? [URL] ?? []
        guard let app = apps.first(where:{ $0.isFileURL && $0.pathExtension.lowercased() == "app" }) else {
            error?.pointee = "请在 Finder 选择一个 App。" as NSString
            return
        }
        uninstallCandidate = app
        showTool("apps")
    }

    private func showCalendar(_ date: Date) {
        requestedTool = nil
        requestedCalendarDate = date
        guard didLaunch else { return }
        showMainWindow()
        NotificationCenter.default.post(name: .lumaOpenPage, object: date)
        requestedCalendarDate = nil
    }

    private func showTool(_ route:String, review: MaintenanceReviewLink? = nil) {
        guard toolNavigation.open(route, review: review) else { return }
        requestedCalendarDate = nil
        requestedTool = route
        guard didLaunch else { return }
        showMainWindow()
        if let review { NotificationCenter.default.post(name: .lumaOpenTool, object: review) }
        else { NotificationCenter.default.post(name: .lumaOpenTool, object: route) }
        if route == "apps", let selected = uninstallCandidate { PureMacToolSession.shared.reviewUninstall(selected) }
        uninstallCandidate = nil
        requestedTool = nil
    }

    @objc private func showMainWindow() {
        popover.performClose(nil)
        if window == nil {
            let bounds = NSRect(x: 0, y: 0, width: 1110, height: 740)
            let newWindow = NSWindow(contentRect: bounds,
                                     styleMask: [.titled, .resizable, .closable, .miniaturizable, .fullSizeContentView],
                                     backing: .buffered, defer: false)
            newWindow.title = "栖光"
            newWindow.titleVisibility = .hidden
            newWindow.titlebarAppearsTransparent = true
            newWindow.titlebarSeparatorStyle = .none
            newWindow.isOpaque = false
            newWindow.backgroundColor = .clear
            newWindow.appearance = NSAppearance(named: .darkAqua)
            newWindow.isReleasedWhenClosed = false
            newWindow.minSize = NSSize(width: 940, height: 650)
            newWindow.contentView = NSHostingView(rootView: RootView(initialPage: requestedTool == nil ? .overview : .tools, engine: engine, initialCalendarDate: requestedCalendarDate, toolNavigation:toolNavigation).preferredColorScheme(.dark))
            newWindow.delegate = self
            newWindow.center()
            window = newWindow
        }
        NSApp.setActivationPolicy(.regular)
        if window?.isMiniaturized == true { window?.deminiaturize(nil) }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func togglePanel() {
        guard let button = item?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            telemetry.opened()
            popover.animates = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        }
    }

    func popoverDidClose(_ notification: Notification) { telemetry.closed() }

    private func makeMainMenu() {
        let main = NSMenu()
        let appMenu = NSMenu(title: "栖光")
        appMenu.addItem(withTitle: "隐藏栖光", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "退出栖光", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(withTitle: "栖光", action: nil, keyEquivalent: "").submenu = appMenu

        let edit = NSMenu(title: "编辑")
        for (title, selector, key) in [("剪切", "cut:", "x"), ("拷贝", "copy:", "c"), ("粘贴", "paste:", "v"), ("全选", "selectAll:", "a")] {
            edit.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        main.addItem(withTitle: edit.title, action: nil, keyEquivalent: "").submenu = edit

        let windows = NSMenu(title: "窗口")
        let show = windows.addItem(withTitle: "打开主窗口", action: #selector(showMainWindow), keyEquivalent: "0")
        show.target = self
        windows.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windows.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        main.addItem(withTitle: windows.title, action: nil, keyEquivalent: "").submenu = windows
        NSApp.mainMenu = main
        NSApp.windowsMenu = windows
    }

    // Exercise the actual AppKit close, status item action and reopen paths on demand.
    private func exerciseLifecycle() {
        func require(_ condition: Bool, _ message: String) {
            guard condition else {
                FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8))
                exit(1)
            }
        }
        require(window?.isVisible == true, "main window did not appear")
        window?.performClose(nil)
        require(window?.isVisible == false, "main window did not close")
        require(NSApp.activationPolicy() == .accessory, "application did not enter menu-bar mode")
        require(!applicationShouldTerminateAfterLastWindowClosed(NSApp), "application requested termination")
        require(item?.button != nil, "status item button unavailable")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
            self.item?.button?.performClick(nil)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                require(self.popover.isShown, "status item did not open its panel")
                self.showMainWindow()
                require(self.window?.isVisible == true && NSApp.activationPolicy() == .regular, "main window did not reopen")
                print("PASS: close last window, remain in menu bar, open status panel, reopen main window")
                NSApp.terminate(nil)
            }
        }
    }
}
