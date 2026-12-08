import Foundation

@main
struct LaunchItemWatchSmoke {
    @MainActor static func main() async throws {
        let base = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let reader = LaunchItemReader(home: base.appending(path: "user"), machineLibrary: base.appending(path: "machine"))
        let fm = FileManager.default
        for scope in LaunchItemScope.allCases { try fm.createDirectory(at: reader.folder(scope), withIntermediateDirectories: true) }
        let user = reader.folder(.userAgents)
        let system = reader.folder(.machineDaemons)
        let item = user.appending(path: "sample.plist")
        func capture() -> [LaunchItemScope: LaunchItemReader.Snapshot] {
            Dictionary(uniqueKeysWithValues: LaunchItemScope.allCases.map { ($0, reader.scan($0)) })
        }
        let data = Data("arbitrary plist bytes".utf8)
        try data.write(to: item)
        let firstRead = reader.scan(.userAgents)
        let warm = reader.scan(.userAgents, previous: firstRead)
        precondition(firstRead.bytesRead == data.count && warm.bytesRead == 0 && firstRead.hashes == warm.hashes)
        var ledger = LaunchItemLedger()
        precondition(ledger.apply(capture(), at: Date()) == 0)
        precondition(ledger.baselines.count == 3 && ledger.baselines["userAgents"]?.hashes.count == 1)
        try data.write(to: item, options: .atomic)
        precondition(ledger.apply(capture(), at: Date()) == 0)
        let second = system.appending(path: "another.plist")
        try Data().write(to: second)
        try Data("edited".utf8).write(to: item)
        precondition(reader.scan(.userAgents, previous: warm).bytesRead == 6)
        precondition(ledger.apply(capture(), at: Date()) == 2)
        precondition(ledger.history.map(\.kind) == [.modified, .added])
        try fm.removeItem(at: item)
        try fm.createSymbolicLink(at: item, withDestinationURL: second)
        precondition(ledger.apply(capture(), at: Date()) == 1)
        precondition(ledger.history.first?.kind == .unverified && reader.scan(.userAgents).unknown.contains("sample.plist"))
        precondition(ledger.apply(capture(), at: Date()) == 0)
        try fm.removeItem(at: item)
        try Data("edited".utf8).write(to: item)
        precondition(ledger.apply(capture(), at: Date()) == 0)
        let tooBig = user.appending(path: "large.plist")
        try Data(repeating: 1, count: 262_145).write(to: tooBig)
        precondition(reader.scan(.userAgents).unknown.contains("large.plist"))
        try fm.removeItem(at: tooBig)
        // A root symlink does not turn the previous contents into removal events.
        let parked = user.deletingLastPathComponent().appending(path: "parked")
        try fm.moveItem(at: user, to: parked)
        try fm.createSymbolicLink(at: user, withDestinationURL: system)
        precondition(reader.scan(.userAgents).issue != nil)
        precondition(ledger.apply(capture(), at: Date()) == 0)
        try fm.removeItem(at: user)
        try fm.moveItem(at: parked, to: user)
        try fm.removeItem(at: item)
        let archive = try JSONEncoder().encode(ledger)
        var restored = try JSONDecoder().decode(LaunchItemLedger.self, from: archive)
        precondition(restored.apply(capture(), at: Date()) == 1 && restored.history.first?.kind == .removed)
        // Published history remains bounded even when many items arrive at once.
        for i in 0..<56 { try data.write(to: user.appending(path: "new-" + String(i) + ".plist")) }
        precondition(restored.apply(capture(), at: Date()) == 56 && restored.history.count == 50)
        let capped = reader.folder(.machineAgents)
        for i in 0..<513 { try Data().write(to: capped.appending(path: String(i) + ".plist")) }
        precondition(reader.scan(.machineAgents).issue != nil)
        let suite = "luma.launch-watch-test." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let watch = LaunchItemWatch(reader: reader, defaults: defaults)
        watch.restore()
        precondition(!watch.enabled && watch.ledger.checked == nil)
        watch.setEnabled(true)
        await watch.refresh()
        precondition(watch.ledger.checked != nil && watch.ledger.history.isEmpty && !watch.coverage.isEmpty)
        try fm.removeItem(at: second)
        let reloaded = LaunchItemWatch(reader: reader, defaults: defaults)
        precondition(reloaded.enabled && reloaded.ledger.checked != nil)
        await reloaded.refresh()
        precondition(reloaded.ledger.history.first?.file == "another.plist")
        reloaded.setEnabled(false)
        let disabled = LaunchItemWatch(reader: reader, defaults: defaults)
        precondition(!disabled.enabled && disabled.ledger.history.isEmpty && disabled.ledger.checked == nil)
        watch.setEnabled(false)
        print("Launch item watch passed: stable hashes, added/changed/removed, partial coverage, size bounds, relaunch and opt-out")
    }
}
