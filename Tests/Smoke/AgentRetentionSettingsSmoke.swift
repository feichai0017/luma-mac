import Foundation

@main struct AgentRetentionSettingsSmoke {
    static func main() throws {
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--read-codex" {
            let store = AgentRetentionSettings(defaults: UserDefaults(suiteName: CommandLine.arguments[2])!)
            precondition(store.retainedProducts() == ["codex"])
            return
        }
        let fileManager = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        let suite = "org.lumaworkbench.RetentionFixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite); _ = defaults.synchronize() }
        let settings = AgentRetentionSettings(defaults: defaults)
        let otherReader = AgentRetentionSettings(defaults: UserDefaults(suiteName: suite)!)
        precondition(settings.retainedProducts().isEmpty)
        precondition(!settings.setRetained(true, product: "../../other"))
        precondition(defaults.persistentDomain(forName: suite)?.isEmpty != false)

        let old = Date().addingTimeInterval(-48 * 3600)
        for app in ["Codex", "Cursor"] {
            let cache = root.appendingPathComponent("Library/Application Support/" + app + "/GPUCache")
            try fileManager.createDirectory(at: cache, withIntermediateDirectories: true)
            let file = cache.appendingPathComponent("shader")
            try Data(repeating: 97, count: 32_768).write(to: file)
            for item in [file, cache] { try fileManager.setAttributes([.modificationDate: old], ofItemAtPath: item.path) }
        }
        var scanner = AgentArtifactScanner(home: root, retention: otherReader)
        scanner.activity = { AgentDesktopActivity() }
        scanner.includeSystem = false
        let before = try MaintenanceReview.scan(scanner: scanner)
        precondition(before.report.reviewableCount == 2)
        let stale = before.candidates.first { $0.product == "codex" }!
        precondition(settings.setRetained(true, product: "codex"))
        precondition(otherReader.retainedProducts() == ["codex"])
        let subprocess = Process()
        subprocess.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        subprocess.arguments = ["--read-codex", suite]
        try subprocess.run()
        subprocess.waitUntilExit()
        precondition(subprocess.terminationStatus == 0)

        let kept = try MaintenanceReview.scan(scanner: scanner)
        precondition(kept.report.reviewableCount == 1 && kept.candidates[0].product == "cursor")
        precondition(kept.report.candidateRevision != before.report.candidateRevision)
        precondition(kept.report.products.first { $0.id == "codex" }?.reasons.contains(where: { $0.state == .excluded }) == true)
        let rows = scanner.artifacts(product: "codex")
        precondition(rows.count == 1 && rows[0].state == .excluded && rows[0].allocatedBytes > 0)
        let exported = try JSONEncoder().encode(rows)
        precondition(String(decoding: exported, as: UTF8.self).contains("\"excluded\""))
        var moved = false
        let rejected = scanner.recycle([stale]) { _ in moved = true }
        precondition(!moved && rejected.first?.moved == false)
        precondition(settings.setRetained(false, product: "codex"))
        let again = try MaintenanceReview.scan(scanner: scanner)
        precondition(again.report.candidateRevision == before.report.candidateRevision && again.report.reviewableCount == 2)

        var checks = 0
        scanner.activity = {
            checks += 1
            if checks == 2 { precondition(settings.setRetained(true, product: "codex")) }
            return AgentDesktopActivity()
        }
        let raced = scanner.recycle([stale]) { _ in moved = true }
        precondition(checks == 2 && !moved && raced.first?.moved == false)
        do {
            try settings.withMovePermission(for: "codex") { moved = true }
            fatalError("Excluded product reached the mover")
        } catch { precondition(!moved) }
        precondition(settings.setRetained(true, product: "cursor"))
        precondition(settings.setRetained(false, product: "codex"))
        precondition(otherReader.retainedProducts() == ["cursor"])
        print("Agent cache retention smoke passed")
    }
}
