import CryptoKit
import Foundation

// All client metadata and login reports come from this fixture. The real account book
// and discovery service use a disposable defaults suite.
private final class DiscoveryFixture: @unchecked Sendable {
    typealias Client = AgentDiscoveryClient
    let lock = NSLock()
    var clients: Set<Client> = [.codex, .claude]
    var login: [AccountProvider: String] = [.codex:"first", .opencode:"open"]
    var fail = Set<AccountProvider>()
    var blocked: (AccountProvider, DispatchSemaphore)?
    var scopes = [Set<Client>]()
    var times = [AccountProvider: [Date]]()
    var blockedReached = false
    var concurrent = 0
    var maximumConcurrent = 0

    func read<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func scan(_ scope: Set<Client>) -> Set<Client> {
        read { scopes.append(scope); return clients.intersection(scope) }
    }

    func observe(_ provider: AccountProvider) throws -> [AccountAutoSetup.Reading] {
        let (identity, failure, gate) = read {
            concurrent += 1
            maximumConcurrent = max(concurrent, maximumConcurrent)
            times[provider, default: []].append(Date())
            let gate = blocked?.0 == provider ? blocked?.1 : nil
            if gate != nil { blocked = nil; blockedReached = true }
            return (login[provider], fail.contains(provider), gate)
        }
        defer { read { concurrent -= 1 } }
        if let gate, gate.wait(timeout: .now() + 5) != .success { throw AccountAutoSetup.Issue.timeout }
        if failure { throw AccountAutoSetup.Issue.timeout }
        guard let identity else { throw AccountAutoSetup.Issue.signedOut }
        let key = SHA256.hash(data: Data((provider.rawValue + identity).utf8)).map { String(format:"%02x",$0) }.joined()
        return [.init(provider: provider, title: identity, binding: key, snapshot: .init(updated: Date(), metrics: [], notes: []))]
    }
}

@MainActor private final class DiscoveryEvents {
    var callback: AgentDiscoveryMonitor.ChangeHandler?
}

@main struct AgentDiscoverySmoke {
    typealias Client = AgentDiscoveryClient

    @MainActor static func until(_ message: String, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(6)
        while !condition() {
            precondition(Date() < deadline, message)
            try await Task.sleep(for: .milliseconds(8))
        }
    }

    @MainActor static func main() async throws {
        let suite = "org.lumaworkbench.discovery.smoke." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = AccountBook(defaults: defaults)
        let fixture = DiscoveryFixture()
        let events = DiscoveryEvents()
        let source = AgentDiscoveryMonitor.Source(installed: fixture.scan, observe: fixture.observe,
            link: { try book.linkNative($0, background: true) }, watch: { _, _, callback in
                events.callback = callback
                return { events.callback = nil }
            })
        let timing = AgentDiscoveryMonitor.Timing(periodic: 20, debounce: 0.02, minimumProbe: 0.08, retry: 0.20, maximumRetry: 1)
        let monitor = AgentDiscoveryMonitor(defaults: defaults, source: source, timing: timing)
        func names() -> Set<String> { Set(book.state.profiles.map(\.name)) }
        monitor.start()
        try await Task.sleep(for: .milliseconds(50))
        precondition(!monitor.preferences.hasConfigured && events.callback == nil)
        precondition(fixture.read { fixture.scopes.isEmpty && fixture.times.isEmpty })
        monitor.refreshInstallationPreview()
        try await until("installation preview") { monitor.hasInventory }
        precondition(monitor.installed == [.codex, .claude] && fixture.read { fixture.times.isEmpty })

        monitor.configure(selected: [.codex,.opencode], discoverNew: true)
        try await until("initial account and baseline") { names() == ["first"] && !monitor.isChecking }
        precondition(monitor.newClients.isEmpty && events.callback != nil)
        let firstID = book.state.activeID
        fixture.read { fixture.login[.codex] = "second" }
        for _ in 0..<50 { events.callback?([.codex]) }
        try await until("account switch") { monitor.accountStatus[.codex] == "second" }
        precondition(names() == ["first","second"] && book.state.activeID == firstID)
        precondition(fixture.read { fixture.times[.codex]?.count == 2 })
        fixture.read { fixture.clients.formUnion([.aider,.opencode]) }
        events.callback?([.aider,.opencode])
        try await until("installation and first account on the opted-in client") {
            monitor.newClients == [.aider,.opencode] && names().contains("open")
        }
        precondition(fixture.read { fixture.times[.claude] == nil })
        monitor.dismiss(.aider)
        monitor.dismiss(.opencode)
        let staleEvent = events.callback
        monitor.sleep()
        fixture.read { fixture.clients.insert(.harness); fixture.login[.codex] = "awake" }
        staleEvent?([.codex,.harness])
        try await Task.sleep(for: .milliseconds(50))
        precondition(events.callback == nil && !names().contains("awake"))
        monitor.wake()
        try await until("wake and installations changed during sleep") {
            monitor.newClients == [.harness] && monitor.accountStatus[.codex] == "awake"
        }

        let gate = DispatchSemaphore(value: 0)
        fixture.read { fixture.login[.codex] = "stale"; fixture.blocked = (.codex, gate) }
        events.callback?([.codex])
        try await until("probe in flight") { fixture.read { fixture.blockedReached } }
        monitor.setEnabled(false)
        fixture.read { fixture.login[.codex] = "resumed" }
        monitor.setEnabled(true)
        gate.signal()
        try await until("stale probe discarded and pending generation completed") { monitor.accountStatus[.codex] == "resumed" }
        precondition(!names().contains("stale") && fixture.read { fixture.maximumConcurrent == 1 })
        let privateReport = try AgentConnectionStatus.read(defaults: defaults, clients: ["codex"])
        precondition(!privateReport.sharing && privateReport.clients.isEmpty)
        defaults.set(true, forKey: AgentConnectionStatus.sharingKey)
        try await until("anonymized status persisted") { monitor.observation(for: .codex)?.login == .confirmed }
        let shared = try AgentConnectionStatus.read(defaults: defaults, clients: ["codex", "harness"])
        let json = String(decoding: try JSONEncoder().encode(shared), as: UTF8.self)
        precondition(shared.sharing && shared.clients.first?.tracked == true && !json.contains("resumed") && !json.contains("stale"))
        monitor.stop()
        precondition(events.callback == nil)
        _ = fixture.read { fixture.clients.insert(.gemini) }

        // Relaunch without a settings view. Missing file-change notifications are covered by the sweep.
        let fast = AgentDiscoveryMonitor.Timing(periodic: 0.12, debounce: 0.015, minimumProbe: 0.035, retry: 0.20, maximumRetry: 1)
        let next = AgentDiscoveryMonitor(defaults: defaults, source: source, timing: fast)
        next.start()
        try await until("preferences and discoveries survive restart") {
            next.newClients == [.gemini,.harness] && next.accountStatus[.codex] == "resumed"
        }
        precondition(next.preferences.selected == [.codex,.opencode] && !next.newClients.contains(.aider))
        fixture.read { fixture.login[.codex] = "timer" }
        try await until("fallback detects account changes with no file event") { next.accountStatus[.codex] == "timer" }
        next.configure(selected: [.opencode], discoverNew: false)
        try await until("selection narrows installation inspection") {
            !next.isChecking && next.installed == [.opencode] && fixture.read { fixture.scopes.last == [.opencode] }
        }
        precondition(next.newClients.isEmpty)
        let count = fixture.read { fixture.times[.opencode]!.count }
        _ = fixture.read { fixture.fail.insert(.opencode) }
        for _ in 0..<24 { events.callback?([.opencode,.codex]) }
        try await until("backoff retries") { fixture.read { (fixture.times[.opencode]?.count ?? 0) >= count + 3 } }
        let failures = fixture.read { Array(fixture.times[.opencode]!.suffix(3)) }
        precondition(failures[1].timeIntervalSince(failures[0]) >= 0.18 && failures[2].timeIntervalSince(failures[1]) >= 0.38)
        next.setEnabled(false)
        let scanned = fixture.read { fixture.scopes.count }
        try await Task.sleep(for: .milliseconds(300))
        precondition(fixture.read { fixture.scopes.count == scanned } && events.callback == nil)
        next.stop()
        let paused = AgentDiscoveryMonitor(defaults: defaults, source: source, timing: fast)
        paused.start()
        precondition(!paused.preferences.enabled && paused.preferences.selected == [.opencode] && events.callback == nil)
        paused.stop()
        try await attachmentMigration()
        try await nativeQuotaOptIn()
        try await realFilesystemSignals()
        print("PASS opt-in, whitelist, deduplication, non-selected install notices, wake, periodic fallback, persistence, stale-result rejection, nonoverlap and failure backoff")
    }
}

extension AgentDiscoverySmoke {
    @MainActor static func nativeQuotaOptIn() async throws {
        let json = #"""
        {"status":"SUCCESS","num_turns":0,"command":{"name":"usage","data":{"groups":[{"name":"Gemini Models","buckets":[
        {"id":"g-week","name":"Weekly","remaining_fraction":0.84,"reset_time":"2026-12-13T00:00:00Z"},
        {"id":"g-5h","name":"Five hour","remaining_fraction":0},{"id":"disabled","name":"Hidden","enabled":false,"remaining_fraction":1},
        {"id":"missing","name":"Missing"},{"id":"invalid","name":"Invalid","remaining_fraction":1.4}]}]}}}
        """#
        let fm = FileManager.default
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: temp) }
        let executable = temp.appendingPathComponent("fake-agy")
        let log = temp.appendingPathComponent("args.log")
        let version = temp.appendingPathComponent("version")
        let output = temp.appendingPathComponent("quota.json")
        try Data(json.utf8).write(to: output)
        try Data("1.5.22".utf8).write(to: version)
        let script = #"""
        #!/bin/sh
        echo "$*" >> "$HOME/args.log"
        case "$*" in
            "--version") cat "$HOME/version" ;;
            "usage --json") cat "$HOME/quota.json" ;;
            *) exit 12 ;;
        esac
        """#
        try Data(script.utf8).write(to: executable)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let query: () throws -> AntigravityNativeQuota.Sample = {
            try AntigravityNativeQuota.query(cli: executable, home: temp, env: ["HOME":temp.path, "PATH":"/usr/bin:/bin"])
        }
        let suite = "org.lumaworkbench.discovery.quota." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let desktopHeartbeat = temp.appendingPathComponent("fixture-desktop.flag")
        let source = AgentDiscoveryMonitor.Source(installed: { $0.intersection([.harness,.antigravity]) },
            observe: { _ in fatalError("no identity probe expected") }, link: { _ in fatalError("no account should be linked") },
            watch: { _,_,_ in nil }, desktopPresence: {
                guard fm.fileExists(atPath: desktopHeartbeat.path) else { return nil }
                let stamp = Date()
                let identity = UsageObservedIdentity(id: "private", title: "DeepSeek · fixture", plan: nil,
                                                     observedAt: stamp, profileID: nil)
                return .init(identity: identity, observedAt: stamp)
            }, nativeQuota: query)
        let monitor = AgentDiscoveryMonitor(defaults: defaults, source: source,
            timing: .init(periodic: 0.10, debounce: 0.01, minimumProbe: 0.03, retry: 0.04, maximumRetry: 0.1))
        monitor.start()
        monitor.configure(selected: [.harness,.antigravity], discoverNew: false)
        try await until("selected agents observed") { monitor.observation(for: .harness)?.installed == true && monitor.observation(for: .antigravity)?.installed == true }
        precondition(!monitor.antigravityQuotaEnabled && !fm.fileExists(atPath: log.path))
        monitor.setAntigravityQuotaEnabled(true)
        try await until("opted-in native quota") { monitor.antigravityQuota != nil }
        precondition(monitor.antigravityQuota?.buckets.map(\.remainingFraction) == [0.84, 0])
        precondition(monitor.antigravityQuota?.buckets.first?.reset != nil && monitor.antigravityQuota?.skipped == 2)
        precondition(monitor.observation(for: .antigravity)?.login == nil && monitor.observation(for: .harness)?.login == nil)
        for _ in 0..<5 { monitor.refreshAntigravityQuota() }
        try await Task.sleep(for: .milliseconds(240))
        let commands = try String(contentsOf: log, encoding: .utf8)
        precondition(commands == "--version\nusage --json\n")
        try Data().write(to: desktopHeartbeat)
        try await until("desktop heartbeat reaches account discovery") {
            monitor.observation(for: .harness)?.login == .confirmed && monitor.accountStatus[.harness] == "DeepSeek · fixture"
        }
        let observation = monitor.observation(for: .harness)!
        precondition(observation.forDisplay(client: "harness", at: Date().addingTimeInterval(92)).login == nil)
        defaults.set(true, forKey: AgentConnectionStatus.sharingKey)
        let shared = try JSONEncoder().encode(AgentConnectionStatus.read(defaults: defaults, clients: ["harness"]))
        precondition(!String(decoding: shared, as: UTF8.self).contains("fixture"))
        try fm.removeItem(at: desktopHeartbeat)
        try await until("revoked desktop observation clears the login label") { monitor.observation(for: .harness)?.login == nil }
        monitor.configure(selected: [.harness], discoverNew: false)
        precondition(!monitor.antigravityQuotaEnabled && monitor.antigravityQuota == nil)
        monitor.setAntigravityQuotaEnabled(true)
        precondition(!monitor.antigravityQuotaEnabled)
        monitor.stop()
        try Data("1.5.21".utf8).write(to: version)
        do { _ = try query(); preconditionFailure("old CLI invoked usage") } catch AntigravityNativeQuota.Issue.unsupported {}
        let afterOld = try String(contentsOf: log, encoding: .utf8)
        precondition(afterOld == commands + "--version\n")
        try Data("1.5.26".utf8).write(to: version)
        for bad in [#"{"status":"ERROR"}"#, #"{"status":"SUCCESS","response":"100%"}"#] {
            try Data(bad.utf8).write(to: output)
            do { _ = try query(); preconditionFailure("unverified output counted") } catch is AntigravityNativeQuota.Issue {}
        }
        do {
            _ = try AntigravityNativeQuota.read(home: temp, environment: ["GEMINI_API_KEY":"fixture"])
            preconditionFailure("key-mode request")
        } catch AntigravityNativeQuota.Issue.apiKey {}
        print("PASS Antigravity native quota opt-in, no identity inference, isolated CLI, freshness, explicit zero, invalid and unsupported data")
    }

    @MainActor static func realFilesystemSignals() async throws {
        let files = FileManager.default
        let home = files.temporaryDirectory.appendingPathComponent("luma-discovery-wire-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? files.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        let claudeHome = home.appendingPathComponent(".claude")
        for dir in [bin, claudeHome] { try files.createDirectory(at: dir, withIntermediateDirectories: true) }
        func tool(_ name: String, _ script: String) throws {
            let output = bin.appendingPathComponent(name)
            try Data(script.utf8).write(to: output, options: .atomic)
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: output.path)
        }
        func swapIdentity(_ email: String) throws {
            let body = ["loggedIn":true, "email":email, "authMethod":"claude.ai"] as [String:Any]
            try JSONSerialization.data(withJSONObject: body).write(to: claudeHome.appendingPathComponent(".credentials.json"), options:.atomic)
        }
        try tool("claude", """
        #!/bin/sh
        test "$1 $2 $3" = 'auth status --json' || exit 1
        /bin/cat "$HOME/.claude/.credentials.json"
        """)
        try swapIdentity("first@example.invalid")
        let suite = "org.lumaworkbench.discovery.wire." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let env = ["PATH":bin.path,"HOME":home.path]
        let inventory = AgentDiscoveryInventory(home:home,environment:env,systemBins:[],applicationDirectories:[])
        let client = AccountAutoSetup(home:home,environment:env)
        let book = AccountBook(defaults:defaults)
        let source = AgentDiscoveryMonitor.Source(installed:{ inventory.installed(only:$0) },observe:client.observeForDiscovery,
            link:{ try book.linkNative($0,background:true) },watch:{ selected,discover,changed in
                guard let watcher = inventory.watch(selected:selected,discoverNew:discover,onChange:changed) else { return nil }
                return { watcher.stop() }
            })
        // The fallback is intentionally longer than the acceptance timeout. A vnode
        // installation or login change must reach the account book without a UI signal.
        let monitor = AgentDiscoveryMonitor(defaults:defaults,source:source,
            timing:.init(periodic:120,debounce:0.05,minimumProbe:0.1,retry:1,maximumRetry:5))
        monitor.configure(selected:[.claude],discoverNew:true)
        monitor.start()
        defer { monitor.stop() }
        try await until("initial synthetic CLI login") { monitor.accountStatus[.claude]?.contains("first@example.invalid") == true }
        try await Task.sleep(for: .milliseconds(450))
        try swapIdentity("second@example.invalid")
        try tool("aider", "#!/bin/sh\n/usr/bin/touch \"$HOME/unselected-cli-ran\"\n")
        try await until("real vnode events update account and inventory with the settings window closed") {
            monitor.newClients.contains(.aider) && monitor.accountStatus[.claude]?.contains("second@example.invalid") == true
        }
        precondition(book.state.profiles.count == 2 && !files.fileExists(atPath:home.appendingPathComponent("unselected-cli-ran").path))
        print("PASS actual vnode install and atomic account-file replacement → official CLI protocol → persisted account, without window or manual scan")
    }
}
