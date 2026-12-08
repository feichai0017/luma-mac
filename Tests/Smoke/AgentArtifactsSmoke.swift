import CoreFoundation
import Darwin
import Foundation

@objc private protocol FixtureMoveByReference {
    @objc(moveItemAtURL:toURL:error:) func moveFixtureReference(_ reference: NSURL, to target: NSURL) throws
}

@main
struct AgentArtifactsSmoke {
    static func main() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
            .appendingPathComponent("fixture-home")
        let project = home.appendingPathComponent("repo")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -3 * 86_400)
        let root = "Library/Application Support/Codex/"
        let cache = home.appendingPathComponent(root + "GPUCache")
        let code = home.appendingPathComponent(root + "Code Cache")
        let trash = home.appendingPathComponent("fake-trash")
        func put(_ relative: String, in base: URL = home) throws -> URL {
            let url = base.appendingPathComponent(relative)
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 88, count: 4096).write(to: url)
            return url
        }
        func age(_ url: URL) throws {
            try fm.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
            guard condition() else { fatalError(message) }
        }
        let gpuFile = try put(root + "GPUCache/shader")
        let codeFile = try put(root + "Code Cache/renderer")
        for url in [gpuFile, codeFile, cache, code] { try age(url) }
        let session = try put(".codex/sessions/example.jsonl")
        let checkpoint = try put(".gemini/tmp/proj/checkpoints/save.json")
        let workspaceFile = try put(".claude/worktrees/task/edited.swift", in: project)
        let largeWork = try put(".claude/worktrees/task/model-output.bin", in: project)
        let descriptor = try FileHandle(forWritingTo: largeWork)
        let block = Data(repeating: 88, count: 1024 * 1024)
        for _ in 0..<17 { try descriptor.write(contentsOf: block) }
        try descriptor.close()
        let userISO = try put("builds/user.iso", in: project)
        let harness = try put(".dsh/storages/session_projcache/sessions/usage")
        for path in [".kimi-code/sessions/id/state.json", ".minimax/config.yaml", ".warp/workflows/local.yaml", ".factory/settings.json"] {
            _ = try put(path)
        }
        let unrelatedDsh = try put(".local/bin/dsh")
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: unrelatedDsh.path)
        try fm.createDirectory(at: trash, withIntermediateDirectories: true)
        let retention = AgentRetentionSettings(defaults: UserDefaults(suiteName: UUID().uuidString)!)
        var scanner = AgentArtifactScanner(home: home, workspace: project, retention: retention)
        scanner.includeSystem = false
        scanner.activity = { AgentDesktopActivity() }
        let inventory = scanner.inventory()
        expect(inventory.count == 15, "inventory must enumerate every known integration")
        expect(inventory.first { $0.id == "harness" }?.installations == [], "unrelated dsh shell is not DeepSeek Harness")
        expect(inventory.first { $0.id == "harness" }?.dataRoots.contains("~/.dsh/storages/session_projcache/sessions") == true,
               "recognize usage projection")
        let rows = scanner.artifacts()
        for added in ["kimi", "minimax", "warp", "droid"] {
            expect(inventory.first { $0.id == added }?.detected == true, "detect " + added)
            expect(rows.contains { $0.product == added && $0.state == .protected }, "protect " + added)
        }
        let candidates = rows.filter { $0.state == .selectable }
        expect(candidates.count == 2, "only two aged renderer caches qualify")
        expect(rows.contains { $0.relativePath == ".claude/worktrees" && $0.state == .protected && $0.source == "workspace" },
               "track and protect workspace trees")
        expect(rows.first { $0.relativePath == ".claude/worktrees" }?.largeFiles.first?.path == ".claude/worktrees/task/model-output.bin",
               "show large work products only inside an attributable workspace")
        expect(rows.contains { $0.relativePath == ".gemini/tmp" && $0.role == .checkpoints && $0.state == .protected },
               "preserve Gemini checkpoints")
        expect(!rows.contains { $0.relativePath.contains("iso") }, "generic file lacks agent provenance")
        let selected = candidates.first { $0.relativePath.hasSuffix("GPUCache") }!
        let retained = candidates.first { $0.relativePath.hasSuffix("Code Cache") }!
        var calls = 0
        func sink(_ reference: NSURL) throws {
            calls += 1
            expect(reference.absoluteString?.hasPrefix("file:///.file/id=") == true, "trash must use a stable object reference")
            try (fm as AnyObject).moveFixtureReference!(reference, to: trash.appendingPathComponent("selected") as NSURL)
        }
        expect(scanner.recycle([], recycler: sink).isEmpty && calls == 0, "empty selection changed disk")
        let protected = rows.first { $0.relativePath == ".codex/sessions" }!
        expect(scanner.recycle([protected], recycler: sink).first?.moved == false && calls == 0, "protected rows cannot move")
        var live = scanner
        live.activity = { AgentDesktopActivity(active: ["Codex.app"]) }
        expect(live.recycle([selected], recycler: sink).first?.moved == false && calls == 0, "recheck running product")
        live.activity = { AgentDesktopActivity(unknown: true) }
        expect(live.recycle([selected], recycler: sink).first?.moved == false && calls == 0, "unverified processes cannot move")
        var race = scanner
        var checks = 0
        race.activity = {
            checks += 1
            return AgentDesktopActivity(active: checks == 2 ? ["Codex.app"] : [])
        }
        let blocked = race.recycle([selected], recycler: sink)
        expect(blocked.first?.moved == false && calls == 0 && checks == 2, "final pre-move process check \(checks) \(blocked)")
        // Insert a hard link to user content, then a symlink nested inside the cache.
        let link = cache.appendingPathComponent("alias")
        try fm.linkItem(at: userISO, to: link)
        expect(!scanner.artifacts(product: "codex").contains { $0.id == selected.id && $0.state == .selectable }, "hard link")
        try fm.removeItem(at: link)
        try fm.createSymbolicLink(at: link, withDestinationURL: workspaceFile)
        expect(!scanner.artifacts(product: "codex").contains { $0.id == selected.id && $0.state == .selectable }, "symlink")
        try fm.removeItem(at: link)
        // A foreign directory substituted for the approved renderer root is retained.
        let original = home.appendingPathComponent("original-cache")
        try fm.moveItem(at: cache, to: original)
        _ = try put(root + "GPUCache/shader")
        try age(cache.appendingPathComponent("shader")); try age(cache)
        expect(scanner.recycle([selected], recycler: sink).first?.moved == false && calls == 0, "reject replaced inode")
        try fm.removeItem(at: cache)
        try fm.moveItem(at: original, to: cache)
        let productRoot = cache.deletingLastPathComponent()
        let savedProduct = home.appendingPathComponent("saved-product")
        try fm.moveItem(at: productRoot, to: savedProduct)
        try fm.createSymbolicLink(at: productRoot, withDestinationURL: savedProduct)
        expect(scanner.recycle([selected], recycler: sink).first?.moved == false && calls == 0, "never follow symlink ancestors")
        expect(!scanner.artifacts(product: "codex").contains { $0.relativePath.hasPrefix(root) }, "symlink ancestor scan")
        try fm.removeItem(at: productRoot)
        try fm.moveItem(at: savedProduct, to: productRoot)
        try age(cache)
        let fresh = scanner.artifacts(product: "codex").first { $0.id == selected.id }!
        expect(fresh.state == .selectable, "restored cache selectable after fresh preview")
        let receipts = scanner.recycle([fresh, fresh], recycler: sink)
        expect(receipts.count == 1 && receipts[0].moved && calls == 1, "one selected fixture moved exactly once: \(receipts)")
        for url in [codeFile, session, checkpoint, userISO, workspaceFile, largeWork, harness] {
            expect(fm.fileExists(atPath: url.path), "preserve unselected or protected data")
        }
        // Stale metadata underneath the same top-level inode invalidates preview.
        try Data(repeating: 90, count: 10).write(to: codeFile)
        expect(scanner.recycle([retained], recycler: sink).first?.moved == false && calls == 1, "modified child")
        var limited = scanner
        limited.budgets = { .init(entries: 2, perRoot: 1, deadline: ProcessInfo.processInfo.systemUptime + 3) }
        expect(limited.artifacts(product: "codex").contains { !$0.complete && $0.state == .incomplete }, "bounded scans report partial")
        do { _ = try AgentArtifactsAPI.artifactsJSON(product: "unknown"); fatalError("unknown filter accepted") } catch {}
        let json = try JSONEncoder().encode(rows)
        expect(!String(decoding: json, as: UTF8.self).contains("signature"), "private revalidation signature exposed")
        // Release build, metadata-only, cold fixtures followed by an immediate warm pass.
        for i in 0..<3000 { _ = try put(".codex/sessions/benchmark/\(i).jsonl") }
        var times: [Double] = []
        for _ in 0..<2 {
            let started = ProcessInfo.processInfo.systemUptime
            let scan = scanner.artifacts(product: "codex")
            times.append((ProcessInfo.processInfo.systemUptime - started) * 1000)
            expect(scan.contains { $0.relativePath == ".codex/sessions" && $0.files == 3001 && $0.complete }, "benchmark accuracy")
        }
        print(String(format: "Agent artifacts OK · 3,001 session files · first %.1f ms · repeat %.1f ms", times[0], times[1]))
    }
}
