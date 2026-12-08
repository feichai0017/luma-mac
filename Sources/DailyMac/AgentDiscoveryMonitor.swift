import Foundation
import Combine

/// Owns discovery for the application's lifetime. Windows only observe or edit its preferences.
@MainActor final class AgentDiscoveryMonitor: ObservableObject {
    typealias Client = AgentDiscoveryClient
    typealias ChangeHandler = @MainActor (Set<Client>) -> Void

    struct Preferences: Codable, Equatable {
        var hasConfigured = false
        var enabled = false
        var selected = Set<Client>()
        var discoverNew = true
    }

    private struct Stored: Codable, Equatable {
        var preferences = Preferences()
        // nil means the first complete inventory has not established a baseline yet.
        var known: Set<Client>?
        var notices = Set<Client>()
    }

    struct Source {
        var installed: (Set<Client>) -> Set<Client>
        var observe: (AccountProvider) throws -> [AccountAutoSetup.Reading]
        var link: @MainActor ([AccountAutoSetup.Reading]) throws -> [UUID]
        var watch: @MainActor (Set<Client>, Bool, @escaping ChangeHandler) -> (@MainActor () -> Void)?

        @MainActor static func live() -> Self {
            Self(installed: { AgentDiscoveryInventory().installed(only: $0) },
                 observe: { try AccountAutoSetup().observeForDiscovery($0) },
                 link: { try AccountBook.shared.linkNative($0, background: true) },
                 watch: { selected, discover, changed in
                guard let watcher = AgentDiscoveryInventory().watch(selected: selected, discoverNew: discover, onChange: changed)
                else { return nil }
                return { watcher.stop() }
            })
        }
    }

    struct Timing {
        var periodic: TimeInterval = 300
        var debounce: TimeInterval = 2
        var minimumProbe: TimeInterval = 20
        var retry: TimeInterval = 60
        var maximumRetry: TimeInterval = 900
    }

    static let shared = AgentDiscoveryMonitor(defaults: .standard, source: .live())
    static let storageKey = "agentDiscovery.preferences.v1"
    @Published private(set) var preferences: Preferences
    @Published private(set) var installed = Set<Client>()
    @Published private(set) var newClients: Set<Client>
    @Published private(set) var accountStatus = [Client: String]()
    @Published private(set) var hasInventory = false
    @Published private(set) var lastChecked: Date?
    @Published private(set) var isChecking = false

    private let defaults: UserDefaults
    private let source: Source
    private let timing: Timing
    private var stored: Stored
    private var started = false
    private var asleep = false
    private var generation = 0
    private var nextSweep = Date.distantFuture
    private var queued = [Client: Date]()
    private var nextProbe = [Client: Date]()
    private var failures = [Client: Int]()
    private var stopWatching: (@MainActor () -> Void)?
    private var timer: Task<Void, Never>?
    private var timerDue: Date?
    private var worker: Task<Void, Never>?
    private var preview: Task<Void, Never>?
    private var active: Bool { started && !asleep && preferences.enabled }
    private var scope: Set<Client> { preferences.discoverNew ? Set(Client.allCases) : preferences.selected }

    init(defaults: UserDefaults, source: Source, timing: Timing = .init()) {
        self.defaults = defaults
        self.source = source
        self.timing = timing
        let data = defaults.data(forKey: Self.storageKey)
        let saved = data.flatMap { try? JSONDecoder().decode(Stored.self, from: $0) } ?? Stored()
        stored = saved
        preferences = saved.preferences
        newClients = saved.notices
    }

    func start() {
        guard !started else { return }
        started = true
        asleep = false
        resetWork()
    }

    func stop() {
        guard started else { return }
        started = false
        resetWork()
    }

    func sleep() {
        guard !asleep else { return }
        asleep = true
        resetWork()
    }

    func wake() {
        guard asleep else { return }
        asleep = false
        resetWork()
    }

    func configure(selected: Set<Client>, discoverNew: Bool) {
        let proposed = Preferences(hasConfigured: true, enabled: true, selected: selected, discoverNew: discoverNew)
        guard proposed != preferences else { return }
        var update = stored
        update.preferences = proposed
        update.notices.subtract(selected.subtracting(preferences.selected))
        if preferences.discoverNew != discoverNew {
            update.known = nil
            update.notices.removeAll()
        }
        save(update)
        resetWork()
    }

    func setEnabled(_ enabled: Bool) {
        guard preferences.hasConfigured, preferences.enabled != enabled else { return }
        var update = stored
        update.preferences.enabled = enabled
        save(update)
        resetWork()
    }

    func dismiss(_ client: Client) {
        var update = stored
        update.notices.remove(client)
        save(update)
    }

    /// An open settings sheet can show installed clients before the user opts in.
    func refreshInstallationPreview() {
        guard !preferences.enabled, preview == nil else { return }
        let version = generation, scan = source.installed
        preview = Task {
            let result = await Task.detached(priority: .utility) { scan(Set(Client.allCases)) }.value
            guard !Task.isCancelled, generation == version else { return }
            installed = result
            hasInventory = true
            preview = nil
        }
    }

    private func save(_ update: Stored) {
        guard update != stored, let data = try? JSONEncoder().encode(update) else { return }
        defaults.set(data, forKey: Self.storageKey)
        stored = update
        if preferences != update.preferences { preferences = update.preferences }
        if newClients != update.notices { newClients = update.notices }
    }

    private func resetWork() {
        generation += 1
        timer?.cancel()
        timer = nil
        timerDue = nil
        preview?.cancel()
        preview = nil
        // Keep the worker slot occupied until the CLI actually returns. Cancelling a
        // Task cannot interrupt a synchronous official status query already in progress.
        worker?.cancel()
        stopWatching?()
        stopWatching = nil
        queued.removeAll()
        nextProbe.removeAll()
        failures.removeAll()
        accountStatus = [:]
        hasInventory = false
        isChecking = false
        nextSweep = .distantPast
        guard active else { return }
        let version = generation
        stopWatching = source.watch(preferences.selected, preferences.discoverNew) { [weak self] changes in
            guard let self, self.generation == version else { return }
            self.notice(changes)
        }
        schedule()
    }

    private func notice(_ clients: Set<Client>) {
        guard active else { return }
        let relevant = clients.intersection(scope)
        guard !relevant.isEmpty else { return }
        let when = Date().addingTimeInterval(timing.debounce)
        for client in relevant {
            queued[client] = min(when, queued[client] ?? .distantFuture)
        }
        schedule()
    }

    private func schedule() {
        guard active, worker == nil else { return }
        let due = min(nextSweep, queued.values.min() ?? .distantFuture)
        guard due != timerDue else { return }
        timer?.cancel()
        timerDue = due
        let delay = max(0, due.timeIntervalSinceNow)
        timer = Task { [weak self] in
            if delay > 0 {
                do { try await Task.sleep(for: .seconds(delay), clock: .continuous) } catch { return }
            }
            guard !Task.isCancelled, let self, self.active, self.worker == nil else { return }
            self.timerDue = nil
            self.worker = Task { await self.check() }
        }
    }

    private func check() async {
        defer {
            isChecking = false
            worker = nil
            schedule()
        }
        guard active, !Task.isCancelled else { return }
        let version = generation, now = Date()
        var targets = Set(queued.filter { $0.value <= now }.keys)
        let complete = nextSweep <= now
        if complete {
            targets = scope
            nextSweep = now.addingTimeInterval(timing.periodic)
        }
        for client in targets { queued[client] = nil }
        guard !targets.isEmpty || complete else { return }
        isChecking = true
        let scan = source.installed, searched = targets
        let present = await Task.detached(priority: .utility) { scan(searched).intersection(searched) }.value
        guard active, version == generation, !Task.isCancelled else { return }
        let updated = (complete ? Set<Client>() : installed.subtracting(targets)).union(present)
        if installed != updated { installed = updated }
        hasInventory = true
        lastChecked = Date()
        if preferences.discoverNew {
            var update = stored
            if let previous = update.known {
                update.notices.formUnion(present.subtracting(previous))
                update.notices.subtract(targets.subtracting(present))
                update.known = previous.subtracting(targets).union(present)
            } else if complete { update.known = present }
            save(update)
        }
        for client in targets.subtracting(present) {
            accountStatus[client] = nil
            nextProbe[client] = nil
            failures[client] = nil
        }
        for client in Client.allCases where present.contains(client) && preferences.selected.contains(client) {
            guard active, generation == version, !Task.isCancelled else { return }
            guard let provider = client.accountProvider else { continue }
            if let earliest = nextProbe[client], earliest > Date() {
                // Retain a change received just after a login check, even if the client
                // does not touch another file before the next periodic sweep.
                queued[client] = min(earliest, queued[client] ?? .distantFuture)
                continue
            }
            let observe = source.observe
            let result = await Task.detached(priority: .utility) { Result { try observe(provider) } }.value
            guard active, generation == version, !Task.isCancelled else { return }
            do {
                let readings = try result.get()
                let linked = try source.link(readings)
                let activeNames = readings.filter(\.active).map(\.title)
                if readings.isEmpty { accountStatus[client] = "客户端尚未确认登录。" }
                else if linked.isEmpty { accountStatus[client] = "已检测到登录，按已有设置保留账户列表。" }
                else if activeNames.isEmpty { accountStatus[client] = "已发现 \(readings.count) 个连接。" }
                else { accountStatus[client] = activeNames.prefix(3).joined(separator: "、") + (activeNames.count > 3 ? " 等 \(activeNames.count) 个当前连接" : "") }
                failures[client] = nil
                nextProbe[client] = Date().addingTimeInterval(timing.minimumProbe)
            } catch DefaultClientFailure.missing {
                accountStatus[client] = "已找到桌面 App，跟踪登录需要安装对应的 CLI。"
                failures[client] = nil
                nextProbe[client] = Date().addingTimeInterval(timing.minimumProbe)
            } catch AccountAutoSetup.Issue.signedOut {
                accountStatus[client] = "客户端尚未确认登录。"
                failures[client] = nil
                nextProbe[client] = Date().addingTimeInterval(timing.minimumProbe)
            } catch {
                let count = min(8, (failures[client] ?? 0) + 1)
                failures[client] = count
                let backoff = min(timing.maximumRetry, timing.retry * pow(2, Double(count - 1)))
                let due = Date().addingTimeInterval(backoff)
                accountStatus[client] = "本次未能核对，稍后自动重试。"
                nextProbe[client] = due
                queued[client] = min(due, queued[client] ?? .distantFuture)
            }
        }
    }
}
