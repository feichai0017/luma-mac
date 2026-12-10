import AppKit
import SwiftUI

@main
struct LumaEntry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.count >= 3, arguments[1] == "agent", arguments[2] == "antigravity-status" {
            exit(AntigravityStatusLine.run(Array(arguments.dropFirst(3))))
        }
        if arguments.count >= 3, arguments[1] == "agent", arguments[2] == "harness-desktop" {
            let setup = HarnessAutoSetup()
            do {
                switch Array(arguments.dropFirst(3)) {
                case ["enable"]: try setup.connectDesktop()
                case ["disable"]: try setup.disconnectDesktop()
                case ["check"]: break
                default: exit(2)
                }
                print(try setup.desktopConnection().rawValue)
                exit(0)
            } catch {
                let message = "无法更新或核对 Harness 桌面版接入。" + error.localizedDescription + "\n"
                FileHandle.standardError.write(Data(message.utf8))
                exit(1)
            }
        }
        if arguments.count >= 3, arguments[1] == "agent", arguments[2] == "harness-observer" {
            let setup = HarnessAutoSetup()
            do {
                switch Array(arguments.dropFirst(3)) {
                case ["enable"]: try setup.setAccountObservationEnabled(true)
                case ["disable"]: try setup.setAccountObservationEnabled(false)
                case ["check"]: break
                default: exit(2)
                }
                print(setup.accountObservationEnabled ? "enabled" : "disabled")
                exit(0)
            } catch {
                FileHandle.standardError.write(Data("无法更新 Harness 账号识别设置。\n".utf8))
                exit(1)
            }
        }
        if let code = SystemToolCLI.run(Array(arguments.dropFirst())) { exit(code) }
        if arguments.count >= 2, arguments[1] == "quota" {
            guard (4...5).contains(arguments.count), arguments[2] == "claude-status", let id = UUID(uuidString:arguments[3]),
                  AccountBook.shared.state.profiles.contains(where: { $0.id == id && $0.source == .claudeStatus }) else { exit(2) }
            do {
                var input = Data()
                while let chunk = try FileHandle.standardInput.read(upToCount:8192), !chunk.isEmpty {
                    guard input.count + chunk.count <= 128*1024 else { exit(2) }
                    input.append(chunk)
                }
                let received = Date()
                let snapshot = try QuotaProfile.captureClaude(input, at: received, folder: QuotaProfile.directory(id),
                                                              launchFingerprint: arguments.count == 5 ? arguments[4] : nil) {
                    try QuotaProfile.subscriptionFingerprint(DefaultClientSwitch().identity(.claude, id: id).binding, for: .claude)
                }
                if snapshot.updated == received {
                    DistributedNotificationCenter.default().post(name:Notification.Name("org.lumaworkbench.quotaEvent"),object:id.uuidString)
                }
                print(snapshot.metrics.map { $0.title+" "+$0.display }.joined(separator:" · "))
            } catch ProfileQuotaError.empty { print("栖光 · 等待服务端配额") }
            catch { exit(1) }
            return
        }
        if arguments.dropFirst().elementsEqual(["agent","shared-quota","--json"]) {
            do { print(String(decoding: try RemoteQuota.export(), as: UTF8.self)) }
            catch { exit(1) }
            return
        }
        if arguments.dropFirst().elementsEqual(["agent","quota","--json"]) {
            do { print(String(decoding:try AgentQuotaReport.read(),as:UTF8.self)) }
            catch { exit(1) }
            return
        }
        if arguments.dropFirst().prefix(2).elementsEqual(["agent","project-cost"]) {
            guard arguments.count == 6 || arguments.count == 8,
                  arguments[3] == "--json", arguments[4] == "--project",
                  let path = usageDirectory(arguments[5]),
                  arguments.count == 6 || arguments[6] == "--period",
                  let period = ProjectCostPeriod(argument: arguments.count == 6 ? "month" : arguments[7]) else {
                FileHandle.standardError.write(Data("Usage: agent project-cost --json --project /absolute/path [--period week|30d|month]\n".utf8))
                exit(2)
            }
            Task.detached {
                do { print(String(decoding: try await ProjectCostQuery.json(path: path, period: period), as: UTF8.self)); exit(0) }
                catch { FileHandle.standardError.write(Data("Could not read local project costs.\n".utf8)); exit(1) }
            }
            dispatchMain()
        }
        if arguments.count >= 3, arguments[1] == "agent", ["calendar", "connections", "usage"].contains(arguments[2]) {
            Task.detached { exit(await AgentActivityQuery.cli(Array(arguments.dropFirst()))) }
            dispatchMain()
        }
        if let code = CPAClientLauncher.run(Array(arguments.dropFirst())) { exit(code) }
        if let code = GatewayClientLauncher.run(Array(arguments.dropFirst())) { exit(code) }
        if let code = AgentMaintenanceQuery.runCLI(Array(arguments.dropFirst())) { exit(code) }
        if let code = AgentArtifactsCLI.run(Array(arguments.dropFirst())) { exit(code) }
        if arguments.dropFirst().elementsEqual(["mcp"]) {
            Task.detached { exit(await AgentBridge.run()) }
            dispatchMain()
        }
        if arguments.dropFirst().elementsEqual(["--check-tool-route"]) {
            exit(ToolRouteCheck.run() ? 0 : 1)
        }
        if arguments.count == 4, arguments[1] == "--render-preview" {
            do {
                try renderPreview(page: arguments[2], destination: URL(fileURLWithPath: arguments[3]))
            } catch {
                FileHandle.standardError.write(Data("Preview failed: \(error)\n".utf8))
                exit(1)
            }
            return
        }
        let app = NSApplication.shared
        let desktop = MenuDesktop(checkLifecycle: arguments.dropFirst().elementsEqual(["--check-menu-lifecycle"]))
        app.delegate = desktop
        withExtendedLifetime(desktop) { app.run() }
    }
}

private enum PreviewError: Error {
    case unknownPage, unavailableBitmap
}

@MainActor
private func renderPreview(page: String, destination: URL) throws {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.appearance = NSAppearance(named: .darkAqua)
    app.finishLaunching()
    let env = ProcessInfo.processInfo.environment
    let fixtureHome = env["LUMA_PREVIEW_FIXTURE"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    let engine = MacEngine(home: fixtureHome ?? FileManager.default.homeDirectoryForCurrentUser)
    let metrics = MenuTelemetry(ledger: fixtureHome.map { UsageLedger(home: $0, environment: [:]) } ?? .shared)
    defer { metrics.closed() }
    let host: NSHostingView<AnyView>
    var bounds: NSRect
    if page == "menu" {
        metrics.opened()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
        host = NSHostingView(rootView: AnyView(MenuPanel(engine: engine, telemetry: metrics, openWindow: {}, quit: {}, openHealth: {})
            .background(LumaTheme.base)))
        bounds = NSRect(origin: .zero, size: host.fittingSize)
    } else {
        let sample = page == "studio-demo"
        let navigation = ToolLibraryNavigation()
        let initial: LumaPage
        if page.hasPrefix("tool-"), navigation.open(String(page.dropFirst(5))) {
            initial = .tools
        } else if let selected = sample ? LumaPage.agents : LumaPage(rawValue: page) {
            initial = selected
        } else { throw PreviewError.unknownPage }
        let previewLedger: UsageLedger?
        if let path = env["LUMA_PREVIEW_FIXTURE"], path.hasPrefix("/"), let fixtureHome {
            previewLedger = UsageLedger(home: fixtureHome, environment: [:])
        } else if sample { throw PreviewError.unknownPage } else { previewLedger = nil }
        let compact = ProcessInfo.processInfo.environment["LUMA_PREVIEW_COMPACT"] == "1"
        bounds = NSRect(x: 0, y: 0, width: compact ? 940 : 1110, height: compact ? 650 : 740)
        host = NSHostingView(rootView: AnyView(RootView(initialPage: initial, engine: engine, previewLedger:previewLedger, toolNavigation:navigation)
            .frame(width: bounds.width, height: bounds.height)
            .background(LumaTheme.base)
            .preferredColorScheme(.dark)))
    }
    let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = bounds
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: page == "studio-demo" ? 1.3 : 0.4))
    if page == "menu" {
        // The scroll view reports its content height after mounting to a window.
        // Match the size that NSHostingController ultimately proposes to NSPopover.
        bounds = NSRect(origin: .zero, size: host.fittingSize)
        window.setContentSize(bounds.size)
        host.frame = bounds
    }
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else { throw PreviewError.unavailableBitmap }
    host.cacheDisplay(in: bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PreviewError.unavailableBitmap }
    try png.write(to: destination, options: .atomic)
}
