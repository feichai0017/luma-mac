import AppKit
import SwiftUI

@main
struct LumaEntry {
    @MainActor
    static func main() {
        let arguments = CommandLine.arguments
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
    let engine = MacEngine()
    let metrics = MenuTelemetry()
    defer { metrics.closed() }
    let host: NSHostingView<AnyView>
    let bounds: NSRect
    if page == "menu" {
        metrics.opened(engine: engine)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.8))
        host = NSHostingView(rootView: AnyView(MenuPanel(engine: engine, telemetry: metrics, openWindow: {}, quit: {})))
        bounds = NSRect(origin: .zero, size: host.fittingSize)
    } else {
        let sample = page == "studio-demo"
        guard let initial = sample ? LumaPage.agents : LumaPage(rawValue: page) else { throw PreviewError.unknownPage }
        let previewLedger: UsageLedger?
        if sample, let path = ProcessInfo.processInfo.environment["LUMA_PREVIEW_FIXTURE"], path.hasPrefix("/") {
            previewLedger = UsageLedger(home:URL(fileURLWithPath:path),environment:[:])
        } else if sample { throw PreviewError.unknownPage } else { previewLedger = nil }
        bounds = NSRect(x: 0, y: 0, width: 1110, height: 740)
        host = NSHostingView(rootView: AnyView(RootView(initialPage: initial, engine: engine, previewLedger:previewLedger)
            .frame(width: bounds.width, height: bounds.height)
            .preferredColorScheme(.dark)))
    }
    let window = NSWindow(contentRect: bounds, styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    host.frame = bounds
    window.displayIfNeeded()
    RunLoop.main.run(until: Date(timeIntervalSinceNow: page == "studio-demo" ? 1.3 : 0.4))
    host.layoutSubtreeIfNeeded()
    host.displayIfNeeded()
    guard let bitmap = host.bitmapImageRepForCachingDisplay(in: bounds) else { throw PreviewError.unavailableBitmap }
    host.cacheDisplay(in: bounds, to: bitmap)
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw PreviewError.unavailableBitmap }
    try png.write(to: destination, options: .atomic)
}
