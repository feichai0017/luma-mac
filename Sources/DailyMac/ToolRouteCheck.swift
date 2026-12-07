import AppKit
import Foundation

@MainActor
enum EmbeddedToolLauncher {
    static func open(_ id: String, probe: UUID? = nil,
                     completion: @escaping @MainActor (NSRunningApplication?, Error?) -> Void) {
        let helper = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PureMac.app")
        guard FileManager.default.fileExists(atPath:helper.path),
              let route = URL(string:"luma-workbench-tool://" + id) else {
            completion(nil,CareFailure("此工具随完整应用包提供。请使用 Scripts/build-app.sh 构建，然后打开 dist/Luma.app。"))
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.arguments = ["--luma-section",id]
        if let probe {
            configuration.arguments += ["--luma-route-check",probe.uuidString]
            configuration.createsNewApplicationInstance = true
            configuration.activates = false
            configuration.addsToRecentItems = false
        }
        NSWorkspace.shared.open([route],withApplicationAt:helper,configuration:configuration) { app,error in
            Task { @MainActor in completion(app,error) }
        }
    }
}

@MainActor
enum ToolRouteCheck {
    /// Open the shipped helper via the same LaunchServices request as the toolbox.
    /// Only the duplicate-finder view's onAppear posts a receipt for our random nonce.
    static func run() -> Bool {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.finishLaunching()
        let nonce = UUID()
        let center = DistributedNotificationCenter.default()
        var visiblePID: pid_t?
        var child: NSRunningApplication?
        var issue: Error?
        let receipt = center.addObserver(forName:NSNotification.Name("org.lumaworkbench.toolcheck." + nonce.uuidString),
            object:nil,queue:.main) { note in
                if let reported = note.object as? String, let pid = Int32(reported) { visiblePID = pid }
        }
        defer {
            center.removeObserver(receipt)
            if let child, !child.isTerminated { _ = child.terminate() }
        }
        EmbeddedToolLauncher.open("duplicates",probe:nonce) { application,error in child = application; issue = error }
        let until = ProcessInfo.processInfo.systemUptime + 18
        while ProcessInfo.processInfo.systemUptime < until {
            RunLoop.current.run(until:Date(timeIntervalSinceNow:0.05))
            if let issue {
                FileHandle.standardError.write(Data((issue.localizedDescription + "\n").utf8))
                return false
            }
            if let child, child.processIdentifier == visiblePID,
               let actual = child.bundleURL.flatMap(CareFiles.canonical),
               let expected = CareFiles.canonical(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/PureMac.app")),
               actual.path == expected.path {
                print("PASS: packaged host opened its embedded PureMac and DuplicateFinderView appeared")
                return true
            }
        }
        FileHandle.standardError.write(Data("Timed out while waiting for the embedded duplicate finder to appear.\n".utf8))
        return false
    }
}
