import Foundation

extension AgentDiscoverySmoke {
    @MainActor static func attachmentMigration() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? files.removeItem(at: home) }
        let apps = home.appendingPathComponent("Applications")
        let contents = apps.appendingPathComponent("DeepSeek Harness.app/Contents")
        let bin = home.appendingPathComponent(".local/bin")
        for dir in [contents, bin] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        let plist = ["CFBundleIdentifier": "com.deepseek.dsh", "CFBundleName": "DeepSeek Harness", "CFBundlePackageType":"APPL"]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: contents.appendingPathComponent("Info.plist"))
        let agy = bin.appendingPathComponent("agy")
        try Data("#!/bin/sh\nexit 1\n".utf8).write(to: agy)
        try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: agy.path)
        let app = apps.appendingPathComponent("Luma.app/Contents/MacOS/Luma").path
        let hooks = AgentAccountAttachments(home: home, environment: [:], luma: app, applicationDirectories: [apps])
        let status = try AntigravityStatusLine(home: home, executable: app)
        let settings = home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        let patch = home.appendingPathComponent(".dsh/profiles/desktop/cordis.patch.yml")
        let suite = "org.lumaworkbench.test.attachments." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = AgentDiscoveryMonitor.Source(installed: { $0.intersection([.codex,.antigravity,.harness]) },
            observe: { _ in [] }, link: { _ in [] }, watch: { _,_,_ in nil },
            antigravityPresence: hooks.antigravityPresence, legacyAttachments: hooks.previouslyConnected,
            reconcile: hooks.reconcile, detach: hooks.disconnect)
        let timing = AgentDiscoveryMonitor.Timing(periodic: 0.18, debounce: 0.02, minimumProbe: 0.04, retry: 0.06, maximumRetry: 0.1)
        func oldPreferences(enabled: Bool) throws {
            let value: [String: Any] = ["preferences": ["hasConfigured": true, "enabled": enabled,
                                                         "selected": ["codex"], "discoverNew": false], "notices": []]
            defaults.set(try JSONSerialization.data(withJSONObject: value), forKey: AgentDiscoveryMonitor.storageKey)
        }
        try oldPreferences(enabled: true)
        try hooks.harness.setAccountObservationEnabled(true)
        try hooks.harness.connectDesktop()
        try status.setEnabled(true)
        let originalPatch = try Data(contentsOf: patch), originalSettings = try Data(contentsOf: settings)
        let monitor = AgentDiscoveryMonitor(defaults: defaults, source: source, timing: timing)
        monitor.start()
        try await until("v1 native desktop and status line adopted at launch") {
            monitor.preferences.selected == [.codex,.antigravity,.harness] &&
            monitor.observation(for: .antigravity)?.attachment == .ready && monitor.observation(for: .harness)?.attachment == .ready
        }
        let migratedPatch = try Data(contentsOf: patch), migratedSettings = try Data(contentsOf: settings)
        precondition(migratedPatch == originalPatch && migratedSettings == originalSettings)
        _ = try status.receive(Data(#"{"product":"antigravity","email":"one@example.invalid"}"#.utf8))
        try await until("fresh masked status appears in the same monitor") {
            monitor.observation(for: .antigravity)?.login == .confirmed
        }
        try hooks.harness.disconnectDesktop()
        try await until("external disconnect observed") { monitor.observation(for: .harness)?.attachment == .disconnected }
        monitor.stop()
        let restarted = AgentDiscoveryMonitor(defaults: defaults, source: source, timing: timing)
        restarted.start()
        try await until("relaunch respects external disconnect") {
            restarted.hasInventory && restarted.observation(for: .harness)?.attachment == .disconnected && !restarted.isChecking
        }
        let detached = try hooks.harness.desktopConnection()
        precondition(detached == .disconnected)
        let foreign = Data(#"{"statusLine":{"type":"command","command":"custom-line"},"theme":"dark"}"#.utf8)
        try foreign.write(to: settings, options: .atomic)
        try await until("foreign status line kept") { restarted.observation(for: .antigravity)?.attachment == .conflict }
        restarted.configure(selected: [.codex], discoverNew: false)
        try await until("explicit removal settles") { restarted.hasInventory && !restarted.isChecking }
        let kept = try Data(contentsOf: settings)
        precondition(kept == foreign && hooks.harness.accountObservationEnabled)
        restarted.stop()

        // A 0.17 user could separately enable a desktop connector with discovery paused.
        try hooks.harness.connectDesktop()
        try oldPreferences(enabled: false)
        let paused = AgentDiscoveryMonitor(defaults: defaults, source: source, timing: timing)
        paused.start()
        try await until("previous global pause also pauses adopted desktop connector") {
            paused.preferences.selected == [.codex,.harness] && !paused.preferences.enabled &&
                (try? hooks.harness.hasDesktopGrant()) == false
        }
        paused.configure(selected: [.harness], discoverNew: false)
        precondition(!paused.preferences.enabled)
        paused.setEnabled(true)
        try await until("resume automatically reconnects selected clients") { paused.observation(for: .harness)?.attachment == .ready }
        paused.configure(selected: [], discoverNew: false)
        try await until("deselection removes desktop grant and leaves Web opt-in intact") {
            (try? hooks.harness.hasDesktopGrant()) == false && hooks.harness.accountObservationEnabled
        }
        paused.stop()
        print("PASS existing opt-ins migrated once; paused preferences, external revoke, account changes, foreign settings and independent Web consent")
    }
}
