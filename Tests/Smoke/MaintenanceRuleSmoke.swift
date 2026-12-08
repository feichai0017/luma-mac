import Foundation
import Darwin

@main struct MaintenanceRuleSmoke {
    static func main() throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let native = CommandLine.arguments.last == "--native-volume"
        let home = root.appendingPathComponent("fixture-home")
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        let suite = "org.luma.test.rules." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var scanner = AgentArtifactScanner(home: home, retention: AgentRetentionSettings(defaults: defaults))
        scanner.activity = { .init() }
        scanner.includeSystem = false
        let store = scanner.customRules
        let sample = MaintenanceRule.example + "\n"
        let name = "shader.yaml"
        let rule = try MaintenanceRule(document: sample)
        precondition(rule.digest.count == 64 && rule.minimumAgeHours == 72 && rule.rendererCache)
        func reject(_ action: () throws -> Void) {
            do { try action(); fatalError("Expected rejection") } catch {}
        }
        for invalid in [sample + "product: claude", sample + "shell: echo hello",
                        sample.replacingOccurrences(of: rule.path, with: "Library/Caches/codex/../sessions"),
                        sample.replacingOccurrences(of: rule.path, with: "Library/Caches/claude/debug"),
                        sample.replacingOccurrences(of: rule.path, with: ".codex/sessions"),
                        sample.replacingOccurrences(of: rule.path, with: "Library/Application Support/Codex/User"),
                        sample.replacingOccurrences(of: rule.path, with: "Library/Caches/codex/**"),
                        sample.replacingOccurrences(of: "codex-renderer-shaders", with: "!local"),
                        sample.replacingOccurrences(of: "minimumAgeHours: 72", with: "minimumAgeHours: 2"),
                        sample + "revision: short", String(repeating: "a", count: 16_385)] {
            reject { _ = try MaintenanceRule(document: invalid) }
        }
        let quoted = try MaintenanceRule(document: sample.replacingOccurrences(of: rule.path, with: "\"" + rule.path + "\"")
            + "source: https://example.invalid/project\nrevision: " + String(repeating: "a", count: 40))
        precondition(quoted.path == rule.path && quoted.source != nil)
        let cache = home.appendingPathComponent(rule.path)
        try fm.createDirectory(at: cache, withIntermediateDirectories: true)
        let data = Data((0..<16384).map { UInt8($0 % 251) })
        let shader = cache.appendingPathComponent("generated.bin")
        try data.write(to: shader)
        let old = Date(timeIntervalSinceNow: -96 * 3600)
        func age(_ url: URL, _ date: Date) throws { try fm.setAttributes([.modificationDate: date], ofItemAtPath: url.path) }
        try age(shader, old); try age(cache, old)
        let draft = try store.preview(document: sample, filename: name)
        precondition(scanner.preview(draft.entry)?.state == .selectable && !fm.fileExists(atPath: store.directory.path))
        try store.install(draft.entry, replacing: draft.replacing)
        func row(_ id: String = rule.id) -> AgentArtifact? { scanner.artifacts(product: "codex").first { $0.ruleID == id } }
        let selected = row()!
        precondition(selected.state == .selectable && scanner.inventory().first { $0.id == "codex" }?.detected == true)
        let report = try MaintenanceReview.scan(product: "codex", scanner: scanner)
        precondition(report.report.reviewableCount == 1 && report.report.reviewableBytes > 0)
        reject { try store.install(draft.entry, replacing: nil) }
        let independent = try MaintenanceRuleStore(home: home).list()
        precondition(independent.map(\.id) == [rule.id])
        try store.change(draft.entry, enabled: false)
        precondition(row() == nil)
        func blocked(_ value: AgentArtifact) {
            let receipts = scanner.recycle([value], recycler: { _ in fatalError("stale move") })
            precondition(receipts.first?.moved == false)
        }
        blocked(selected)
        let disabled = try store.list().first!
        try store.change(disabled, enabled: true)
        blocked(selected)
        let active = try store.list().first!
        let opened = try FileHandle(forReadingFrom: shader)
        blocked(row()!)
        try opened.close()
        _ = scanner.retention.setRetained(true, product: "codex")
        precondition(row()?.state == .excluded)
        _ = scanner.retention.setRetained(false, product: "codex")
        try age(shader, Date(timeIntervalSinceNow: -48*3600))
        precondition(row()?.state == .ruleAge)
        try age(shader, old)
        let tagPath = "Library/Caches/codex/test-artifacts"
        let tagRule = sample.replacingOccurrences(of: rule.id, with: "test-artifacts").replacingOccurrences(of: rule.path, with: tagPath)
        let tagDraft = try store.preview(document: tagRule, filename: "tag.yml")
        try store.install(tagDraft.entry, replacing: nil)
        let tagged = home.appendingPathComponent(tagPath)
        try fm.createDirectory(at: tagged, withIntermediateDirectories: true)
        let taggedFile = tagged.appendingPathComponent("cache")
        try data.write(to: taggedFile)
        precondition(row("test-artifacts")?.state == .missingCacheEvidence)
        let marker = tagged.appendingPathComponent("CACHEDIR.TAG")
        try Data("Signature: 8a477f597d28d172789f06886806bc55\n# cache\n".utf8).write(to: marker)
        for url in [taggedFile, marker, tagged] { try age(url, old) }
        precondition(row("test-artifacts")?.state == .selectable)
        let overlapping = tagRule.replacingOccurrences(of: "id: test-artifacts", with: "id: other").replacingOccurrences(of: tagPath, with: tagPath.uppercased())
        reject { _ = try store.preview(document: overlapping, filename: "bad.yml") }
        reject { _ = try store.preview(document: tagRule.replacingOccurrences(of: "id: test-artifacts", with: "id: other")
            .replacingOccurrences(of: tagPath, with: tagPath + "/nested"), filename: "nested.yml") }
        let prior = row("test-artifacts")!
        try fm.removeItem(at: marker)
        blocked(prior)
        let link = tagged.appendingPathComponent("foreign")
        try fm.createSymbolicLink(at: link, withDestinationURL: shader)
        precondition(row("test-artifacts")?.state == .incomplete)
        if native {
            let journal = AgentCleanupJournal(directory: root.appendingPathComponent("journal"))
            let result = scanner.recycle([row()!], journal: journal)
            guard result.first?.moved == true else { fatalError("Native custom-rule move: " + (result.first?.message ?? "no receipt")) }
            precondition(!fm.fileExists(atPath: cache.path))
            let receipt = try journal.entries().first { $0.original.standardizedFileURL.path == cache.path }!
            try journal.restore(id: receipt.id)
            let restored = try Data(contentsOf: shader)
            precondition(restored == data)
            print("PASS native custom-rule Trash and exact restore")
        }
        try store.change(active, enabled: nil)
        precondition(row() == nil)
        try Data("corrupt".utf8).write(to: store.directory.appendingPathComponent("rules.json"))
        precondition(row("test-artifacts") == nil)
        reject { _ = try store.list() }
        print("PASS YAML grammar, provenance, dry-run, install, overlap, stale and disabled previews, occupied files, evidence, age, retention and invalid-store protection")
    }
}
