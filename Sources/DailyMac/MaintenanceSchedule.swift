import Combine
import Darwin
import Foundation

struct MaintenanceScheduleOptions: Codable, Equatable {
    static let known = Set(AgentProductRule.all.map(\.id))
    var enabled = false
    var allProducts = true
    var productIDs = Set<String>()
    var hour = 10
    var minimumBytes: Int64 = 512 * 1_048_576

    var scope: Set<String> { allProducts ? Self.known : productIDs.intersection(Self.known) }
    var valid: Bool { (0...23).contains(hour) && minimumBytes >= 0 && productIDs.isSubset(of: Self.known) }
}

struct MaintenanceScheduledResult: Codable {
    let observedAt: Date
    let scope: Set<String>
    let productsWithData: Int
    let partialItems: Int
    let uncertainItems: Int
    let candidateCount: Int
    let candidateBytes: Int64
}

@MainActor final class MaintenanceSchedule: ObservableObject {
    static let shared = MaintenanceSchedule()
    @Published private(set) var options: MaintenanceScheduleOptions
    @Published private(set) var latest: MaintenanceScheduledResult?
    @Published private(set) var busy = false
    @Published private(set) var issue: String?

    private let defaults: UserDefaults
    private let lockURL: URL
    private let calendar: Calendar
    private let now: () -> Date
    private let scanProducts: @Sendable (Set<String>) async throws -> [AgentArtifact]
    private var heartbeat: AnyCancellable?
    private var asleep = false
    private var skippedDay: Date?
    private var job: Task<Void, Never>?
    private var runID: UUID?
    private struct Worker {
        let id: UUID
        let scope: Set<String>
        let task: Task<[AgentArtifact], Error>
        var servesForeground: Bool
    }
    private var worker: Worker?
    private static let prefs = "maintenance.daily.options.v1"
    private static let summary = "maintenance.daily.latest.v1"
    private static let attempt = "maintenance.daily.attempt.v1"

    init(defaults: UserDefaults = .standard,
         lockURL: URL = FileManager.default.temporaryDirectory.appendingPathComponent("org.lumaworkbench.maintenance-day.lock"),
         calendar: Calendar = .autoupdatingCurrent, now: @escaping () -> Date = Date.init,
         scan: @escaping @Sendable (Set<String>) async throws -> [AgentArtifact] = { try await MaintenanceSchedule.collect($0) }) {
        self.defaults = defaults; self.lockURL = lockURL; self.calendar = calendar; self.now = now; self.scanProducts = scan
        let stored = defaults.data(forKey: Self.prefs).flatMap { try? JSONDecoder().decode(MaintenanceScheduleOptions.self, from: $0) }
        if let stored, stored.valid { options = stored } else { options = MaintenanceScheduleOptions() }
        latest = defaults.data(forKey: Self.summary).flatMap { try? JSONDecoder().decode(MaintenanceScheduledResult.self, from: $0) }
    }

    var shouldPrompt: Bool {
        guard options.enabled, let latest, latest.scope == options.scope, calendar.isDate(latest.observedAt, inSameDayAs: now()) else { return false }
        return latest.candidateCount > 0 && latest.candidateBytes >= options.minimumBytes
    }

    func configure(_ update: (inout MaintenanceScheduleOptions) -> Void) {
        var value = options
        update(&value)
        guard value.valid, value != options, let data = try? JSONEncoder().encode(value) else { return }
        if !value.enabled || value.scope != options.scope { cancelBackground() }
        options = value
        defaults.set(data, forKey: Self.prefs)
    }

    // Reuse the existing half-hour growth monitor's completed ticks, including
    // voluntary refreshes. There is no additional clock, notification or login item.
    func start(heartbeat source: Published<Bool>.Publisher) {
        guard heartbeat == nil else { return }
        heartbeat = source.dropFirst().filter { !$0 }.sink { [weak self] _ in self?.tick() }
    }
    func stop() { heartbeat = nil; cancelBackground() }
    func sleep() { asleep = true; cancelBackground() }
    func wake() {
        asleep = false
        let date = now()
        if calendar.component(.hour, from: date) == options.hour {
            skippedDay = calendar.startOfDay(for: date)
        }
    }

    private func cancelBackground() {
        job?.cancel(); job = nil; runID = nil; busy = false
        if worker?.servesForeground == false { worker?.task.cancel() }
    }

    // Claim before scanning. The per-user file lock closes the race between two
    // app processes. A crash after claiming cannot trigger a second scan that day.
    private func claim(_ day: Date) -> Bool {
        if let previous = defaults.object(forKey: Self.attempt) as? Date, previous >= day { return false }
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK, 0o600)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var node = stat()
        guard fstat(fd, &node) == 0, node.st_mode & S_IFMT == S_IFREG, node.st_uid == getuid(),
              flock(fd, LOCK_EX | LOCK_NB) == 0, defaults.synchronize() else { return false }
        if let previous = defaults.object(forKey: Self.attempt) as? Date, previous >= day { return false }
        guard let raw = defaults.data(forKey: Self.prefs),
              let saved = try? JSONDecoder().decode(MaintenanceScheduleOptions.self, from: raw), saved == options else { return false }
        defaults.set(day, forKey: Self.attempt)
        return defaults.synchronize()
    }

    private func tick() {
        let date = now()
        let day = calendar.startOfDay(for: date)
        guard options.enabled, !asleep, !busy, !options.scope.isEmpty, skippedDay != day,
              calendar.component(.hour, from: date) == options.hour, claim(day) else { return }
        let id = UUID(), scope = options.scope
        runID = id; busy = true; issue = nil
        job = Task { [weak self] in
            guard let self else { return }
            defer { if runID == id { busy = false; job = nil; runID = nil } }
            do {
                let items = try await read(scope, foreground: false)
                try Task.checkCancellation()
                guard runID == id, options.enabled, options.scope == scope else { return }
                let report = MaintenanceReview.summarize(items, now: now()).report
                let value = MaintenanceScheduledResult(observedAt: report.observedAt, scope: scope,
                    productsWithData: report.products.count, partialItems: report.products.reduce(0) { $0 + $1.partialCount },
                    uncertainItems: items.filter { $0.state == .uncertain }.count,
                    candidateCount: report.reviewableCount, candidateBytes: report.reviewableBytes)
                let data = try JSONEncoder().encode(value)
                defaults.set(data, forKey: Self.summary)
                latest = value
            } catch {
                if runID == id && !Task.isCancelled { issue = "本次复查未完成" }
            }
        }
    }

    /// An overlapping interactive review shares the same in-flight scan; only
    /// products missing from that scan are measured afterward. No stale cache.
    func foregroundReview(product: String? = nil) async throws -> MaintenanceReview.Snapshot {
        let scope = product.map { Set([$0]) } ?? MaintenanceScheduleOptions.known
        let items = try await read(scope, foreground: true)
        return MaintenanceReview.summarize(items, product: product)
    }

    private func read(_ ids: Set<String>, foreground: Bool) async throws -> [AgentArtifact] {
        var pending = ids
        var rows: [AgentArtifact] = []
        while !pending.isEmpty {
            try Task.checkCancellation()
            if let previous = worker, previous.task.isCancelled {
                _ = await previous.task.result
                if worker?.id == previous.id { worker = nil }
                continue
            }
            if worker == nil {
                let scope = pending, collect = scanProducts
                let task = Task.detached(priority: foreground ? .userInitiated : .utility) { try await collect(scope) }
                worker = Worker(id: UUID(), scope: scope, task: task, servesForeground: foreground)
            } else if foreground { worker?.servesForeground = true }
            guard let active = worker else { break }
            defer { if worker?.id == active.id { worker = nil } }
            let batch = try await active.task.value
            try Task.checkCancellation()
            rows += batch.filter { pending.contains($0.product) }
            pending.subtract(active.scope)
        }
        return rows
    }

    nonisolated private static func collect(_ scope: Set<String>) async throws -> [AgentArtifact] {
        var scanner = AgentArtifactScanner()
        if scope == MaintenanceScheduleOptions.known { return scanner.artifacts() }
        let live = scanner.activity()
        scanner.activity = { live }
        let deadline = ProcessInfo.processInfo.systemUptime + 6
        scanner.budgets = { .init(deadline: deadline) }
        var rows: [AgentArtifact] = []
        for id in scope.sorted() {
            try Task.checkCancellation()
            rows += scanner.artifacts(product: id)
        }
        return rows
    }
}
