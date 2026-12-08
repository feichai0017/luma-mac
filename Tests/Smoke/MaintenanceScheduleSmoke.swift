import Combine
import Foundation

private final class Pulse { @Published var busy = false }
private actor Counter {
    var scopes: [Set<String>] = []
    private var held = false
    func hold() { held = true }
    func release() { held = false }
    func scan(_ scope: Set<String>) async throws -> [AgentArtifact] {
        scopes.append(scope)
        while held { try await Task.sleep(nanoseconds: 3_000_000) }
        try Task.checkCancellation()
        return scope.sorted().map { id in
            AgentArtifact(product: id, source: "home", role: .cache, state: .selectable, relativePath: "fixture",
                          allocatedBytes: 8192, files: 1, complete: true, signature: id, largeFiles: [])
        }
    }
}

@main private struct MaintenanceScheduleSmoke {
    @MainActor static func main() async throws {
        let suite = "org.lumaworkbench.ScheduleFixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); _ = defaults.synchronize() }
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let first = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10, minute: 10))!
        var time = first
        let counter = Counter(), pulse = Pulse()
        let lock = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("day.lock")
        func make() -> MaintenanceSchedule {
            MaintenanceSchedule(defaults: defaults, lockURL: lock, calendar: cal, now: { time }) { scope in
                try await counter.scan(scope)
            }
        }
        func beat() { pulse.busy = true; pulse.busy = false }
        func settle(_ object: MaintenanceSchedule) async throws {
            for _ in 0..<300 where object.busy { try await Task.sleep(nanoseconds: 5_000_000) }
            precondition(!object.busy)
        }
        let monitor = make()
        monitor.start(heartbeat: pulse.$busy)
        beat()
        precondition(!monitor.busy && monitor.latest == nil)
        monitor.configure { $0.enabled = true; $0.allProducts = false; $0.minimumBytes = 8192 }
        beat()
        precondition(!monitor.busy && monitor.latest == nil)
        monitor.configure { $0.productIDs = ["codex"] }
        monitor.configure { $0.productIDs = ["invalid"] }
        precondition(monitor.options.productIDs == ["codex"])
        await counter.hold()
        beat(); beat()
        let other = make()
        other.start(heartbeat: pulse.$busy)
        beat()
        precondition(monitor.busy && !other.busy)
        let interactive = Task { try await monitor.foregroundReview() }
        try await Task.sleep(nanoseconds: 20_000_000)
        await counter.release()
        let snapshot = try await interactive.value
        try await settle(monitor)
        precondition(snapshot.report.products.count == MaintenanceScheduleOptions.known.count)
        let scopes = await counter.scopes
        precondition(scopes == [["codex"], MaintenanceScheduleOptions.known.subtracting(["codex"])])
        precondition(monitor.latest?.candidateBytes == 8192 && monitor.shouldPrompt && monitor.latest?.productsWithData == 1)
        beat()
        precondition(!monitor.busy && !other.busy)
        other.stop()
        monitor.configure { $0.minimumBytes = 8193 }
        precondition(!monitor.shouldPrompt)
        monitor.stop()
        let next = make()
        next.start(heartbeat: pulse.$busy)
        precondition(next.latest?.candidateCount == 1 && next.options.productIDs == ["codex"])
        beat(); precondition(!next.busy)
        next.sleep()
        time = first.addingTimeInterval(86400)
        beat(); precondition(!next.busy)
        next.wake(); beat(); precondition(!next.busy)
        time = time.addingTimeInterval(3600)
        beat(); precondition(!next.busy)
        time = first.addingTimeInterval(2 * 86400)
        await counter.hold()
        beat(); precondition(next.busy)
        next.configure { $0.enabled = false }
        await counter.release()
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(!next.busy && next.latest?.observedAt == first && !next.shouldPrompt)
        next.configure { $0.enabled = true; $0.allProducts = true; $0.minimumBytes = 0 }
        beat(); precondition(!next.busy)
        time = first.addingTimeInterval(3 * 86400)
        beat()
        try await settle(next)
        precondition(next.latest?.candidateCount == MaintenanceScheduleOptions.known.count && next.shouldPrompt)
        next.stop()
        print("Maintenance schedule fixtures passed")
    }
}
