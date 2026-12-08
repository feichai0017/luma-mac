import Foundation

private struct Failure: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private func require(_ condition: @autoclosure () -> Bool, _ message: String) throws {
    if !condition() { throw Failure(message) }
}

private func put(_ data: Data, at url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: url)
}

private func putJSONLines(_ objects: [[String: Any]], at url: URL) throws {
    var data = Data()
    for object in objects {
        data.append(try JSONSerialization.data(withJSONObject: object))
        data.append(0x0a)
    }
    try put(data, at: url)
}

@MainActor
private func waitUntil(_ label: String, _ ready: () -> Bool) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(15))
    while !ready() {
        guard clock.now < deadline else { throw Failure("Timed out: " + label) }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

@main
private struct EngineSmoke {
    @MainActor
    static func main() async {
        do {
            guard CommandLine.arguments.count == 2 else { throw Failure("Pass a temporary test directory") }
            try await run(in: URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true))
            print("PASS: isolated cache scan, cancellation and restart, local usage, and preserved fixtures")
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error)\n".utf8))
            exit(1)
        }
    }

    @MainActor
    private static func run(in scratch: URL) async throws {
        let fs = FileManager.default
        let home = scratch.appendingPathComponent("synthetic-user", isDirectory: true)
        let cache = home.appendingPathComponent("Library/Caches/Homebrew/downloads", isDirectory: true)
        let small = cache.appendingPathComponent("test-bottle.tar.gz")
        let keep = scratch.appendingPathComponent("unrelated-folder", isDirectory: true)
        let keepFile = keep.appendingPathComponent("user-file.bin")
        let smallData = Data(repeating: 0x37, count: 8192)
        let unrelated = Data(repeating: 0x29, count: 4 * 1024 * 1024)
        try put(smallData, at: small)
        try put(unrelated, at: keepFile)
        let link = cache.appendingPathComponent("external-link")
        try fs.createSymbolicLink(at: link, withDestinationURL: keep)
        let linkedRoot = home.appendingPathComponent("Library/Caches/pip", isDirectory: true)
        try fs.createSymbolicLink(at: linkedRoot, withDestinationURL: keep)

        let codexTemp = home.appendingPathComponent(".codex/tmp/arg0", isDirectory: true)
        let codexTempFile = codexTemp.appendingPathComponent("test-run/output.bin")
        let claudeCacheFile = home.appendingPathComponent(".claude/cache/test-cache.bin")
        let harnessGPU = home.appendingPathComponent("Library/Application Support/@deepseek-ai/dsh-desktop/GPUCache/blob")
        let harnessSession = home.appendingPathComponent(".dsh/sessions/synthetic/session.jsonl.zstd")
        let fileHistory = home.appendingPathComponent(".claude/file-history/saved-edits")
        let custom = home.appendingPathComponent(".codex/custom-user-files/data")
        for file in [codexTempFile, claudeCacheFile, harnessGPU, harnessSession, fileHistory, custom] { try put(smallData, at: file) }
        try fs.createSymbolicLink(at: codexTemp.appendingPathComponent("external-command"), withDestinationURL: keep)

        let now = Date()
        let stamp = ISO8601DateFormatter().string(from: now)
        let partition = DateFormatter()
        partition.locale = Locale(identifier: "en_US_POSIX")
        partition.calendar = Calendar(identifier: .gregorian)
        partition.dateFormat = "yyyy/MM/dd"
        let codexFile = home.appendingPathComponent(".codex/sessions/\(partition.string(from: now))/rollout-smoke.jsonl")
        let claudeFile = home.appendingPathComponent(".claude/projects/smoke/claude-smoke.jsonl")
        let secretText = "synthetic-body-not-for-the-interface"
        func codexUsage(input: Int, output: Int, cached: Int, cumulative: [String: Int]) -> [String: Any] {
            ["timestamp": stamp, "type": "event_msg", "payload": ["type": "token_count",
              "info": ["last_token_usage": ["input_tokens": input, "output_tokens": output,
                                            "cached_input_tokens": cached, "total_tokens": input + output],
                       "total_token_usage": cumulative]]]
        }
        let first = codexUsage(input: 30, output: 1, cached: 6, cumulative: ["input_tokens": 30, "output_tokens": 1, "cached_input_tokens": 6, "total_tokens": 31])
        let last = codexUsage(input: 1234, output: 43, cached: 100, cumulative: ["input_tokens": 1264, "output_tokens": 44, "cached_input_tokens": 106, "total_tokens": 1308])
        try putJSONLines([
            ["timestamp": stamp, "type": "turn_context", "payload": ["turn_id": "test-turn"]],
            first, last, last
        ], at: codexFile)
        func claudeUsage(id: String, input: Int, output: Int, cached: Int, written: Int) -> [String: Any] {
            ["timestamp": stamp, "type": "assistant", "requestId": "request-" + id,
             "message": ["id": id, "model": "synthetic-model",
                         "content": [["type": "text", "text": secretText]],
                         "usage": ["input_tokens": input, "output_tokens": output,
                                   "cache_read_input_tokens": cached,
                                   "cache_creation_input_tokens": written]]]
        }
        let tail = claudeUsage(id: "message-2", input: 802, output: 16, cached: 82, written: 5)
        try putJSONLines([
            claudeUsage(id: "message-1", input: 10, output: 1, cached: 1, written: 0),
            tail, tail
        ], at: claudeFile)
        let codexBefore = try Data(contentsOf: codexFile)
        let claudeBefore = try Data(contentsOf: claudeFile)

        let projections = home.appendingPathComponent(".dsh/storages/session_projcache/sessions", isDirectory: true)
        func harnessProjection(_ name: String, input: Int, seeded: Bool = false, version: Int = 7) throws {
            let doc: [String: Any] = ["version": version, "record": [
                "identity": ["isSeeded": seeded, "inheritedEventCount": seeded ? 8 : 0],
                "rows": ["tokenUsage": ["ver": 2, "val": [
                    "totals": ["uncachedInputTokens": input, "cacheReadTokens": 20, "cacheWriteTokens": 3, "outputTokens": 9],
                    "last": ["turn": 2, "step": 1]]],
                  "title": ["val": secretText]]]]
            try put(try JSONSerialization.data(withJSONObject: doc), at: projections.appendingPathComponent(name))
        }
        try harnessProjection("main.json", input: 150)
        try harnessProjection("second.json", input: 10)
        try harnessProjection("fork.json", input: 150, seeded: true)
        try harnessProjection("future.json", input: 5000, version: 99)
        try fs.createSymbolicLink(at: projections.appendingPathComponent("linked.json"),
                                  withDestinationURL: projections.appendingPathComponent("main.json"))

        let model = MacEngine(home: home)
        try require(model.lastScan == nil && model.items.isEmpty, "Opening the app should not deep-scan")
        await model.loadRecentScan()
        try require(model.recentScan == nil, "An empty activity log should leave the overview empty")
        let corruptHistory = ScanActivityStore(home: scratch.appendingPathComponent("corrupt-home"))
        try put(Data("invalid".utf8), at: corruptHistory.directory.appendingPathComponent("scans.json"))
        let damaged = MacEngine(home: scratch.appendingPathComponent("corrupt-home"))
        await damaged.loadRecentScan()
        try require(damaged.recentScanReadFailed && damaged.recentScan == nil, "An unreadable history must not look empty")
        model.startScan()
        model.cancelScan()
        model.startScan()
        try await waitUntil("second scan") { !model.isScanning && model.lastScan != nil }
        let history = ScanActivityStore(home: home)
        try await waitUntil("persisted scan activity") { (try? history.read().count) == 1 }
        let saved = try history.read()[0]
        try require(saved.date == model.lastScan && saved.locations == model.items.count &&
                    saved.bytes == model.items.reduce(0) { $0 + $1.bytes },
                    "Only the completed scan should be persisted, with measured candidate bytes")
        let reopened = MacEngine(home: home)
        await reopened.loadRecentScan()
        try require(reopened.recentScan?.id == saved.id && reopened.lastScan == nil &&
                    reopened.items.isEmpty && !reopened.isScanning,
                    "The overview must restore the summary without starting a scan or restoring old candidates")
        try history.append(saved)
        let sameScanCount = try history.read().count
        try require(sameScanCount == 1, "Replayed scan should not create a second event")

        guard let brew = model.items.first(where: { $0.path.contains("Homebrew/downloads") }) else {
            throw Failure("Fixture cache not detected")
        }
        try require(brew.bytes > 0 && brew.bytes < Int64(unrelated.count), "External symlink included in size")
        try require(!brew.partial, "A fully enumerable cache was marked partial")
        try require(!model.items.contains(where: { $0.path.hasSuffix("Caches/pip") }), "A symlinked root was scanned")

        let artifacts = model.items.filter { $0.agentProduct != nil }
        try require(Set(artifacts.map(\.id)) == [".codex/tmp/arg0", ".claude/cache", "Library/Application Support/@deepseek-ai/dsh-desktop/GPUCache"], "Incorrect Agent artifact locations")
        try require(artifacts.allSatisfy { $0.scanInode != nil && $0.scanDevice != nil }, "Missing scanned directory identity")
        try require(artifacts.allSatisfy { $0.bytes > 0 && $0.bytes < Int64(unrelated.count) && $0.artifactKind != nil },
                    "An artifact has no category, measured zero, or counted content outside its root")
        for file in [fileHistory, custom, claudeFile, codexFile, harnessSession, projections] {
            try require(!model.items.contains { file.path == $0.path || file.path.hasPrefix($0.path + "/") },
                        "History or user-owned content offered as a scan candidate")
        }

        model.loadUsage()
        try await waitUntil("Agent usage") { !model.isLoadingUsage }
        let codex = model.agents.first { $0.title.lowercased().contains("codex") }
        let claude = model.agents.first { $0.title.lowercased().contains("claude") }
        let harness = model.agents.first { $0.id == "deepseek-harness" }
        try require(harness?.inputTokens == 206 && harness?.outputTokens == 18 && harness?.cachedTokens == 40,
                    "Wrong Harness total, inherited history or wrong storage version included")
        try require(harness?.usageCaption == "2 个独立会话 · 已读样本累计", "Wrong Harness sampling label")
        try require(codex?.inputTokens == 1264 && codex?.outputTokens == 44 && codex?.cachedTokens == 106,
                    "Wrong Codex counters for two calls and one replay: \(String(describing: codex))")
        try require(claude?.inputTokens == 900 && claude?.outputTokens == 17 && claude?.cachedTokens == 83,
                    "Wrong Claude counters for two calls and one replay: \(String(describing: claude))")
        try require(model.agents.allSatisfy { !$0.detail.contains(secretText) }, "Message content in a summary")

        let smallAfter = try Data(contentsOf: small)
        let keepAfter = try Data(contentsOf: keepFile)
        let codexAfter = try Data(contentsOf: codexFile)
        let claudeAfter = try Data(contentsOf: claudeFile)
        try require(smallAfter == smallData && keepAfter == unrelated, "Scan changed a fixture file")
        try require(codexBefore == codexAfter && claudeBefore == claudeAfter, "Usage parser changed a session")
        for file in [codexTempFile, claudeCacheFile, fileHistory, custom] {
            let contents = try Data(contentsOf: file)
            try require(contents == smallData, "Agent scan changed a fixture file")
        }

        let olderHome = scratch.appendingPathComponent("older-format-user", isDirectory: true)
        let olderFile = olderHome.appendingPathComponent(".claude/projects/project/session.jsonl")
        let formatter = ISO8601DateFormatter()
        func unkeyedUsage(age: TimeInterval, input: Int) -> [String: Any] {
            ["timestamp": formatter.string(from: now.addingTimeInterval(-age)), "type": "assistant",
             "message": ["usage": ["input_tokens": input, "output_tokens": 1]]]
        }
        try putJSONLines([unkeyedUsage(age: 80, input: 120), unkeyedUsage(age: 60, input: 125)], at: olderFile)
        let older = MacEngine(home: olderHome)
        older.loadUsage()
        try await waitUntil("unkeyed history") { !older.isLoadingUsage }
        let fallback = older.agents.first { $0.id == "claude" }
        try require(fallback?.inputTokens == 125 && fallback?.outputTokens == 1 && fallback?.sampledEvents == 0,
                    "Unkeyed history should report the latest reading without a sample total")

        let emptyHome = scratch.appendingPathComponent("empty-user", isDirectory: true)
        try fs.createDirectory(at: emptyHome, withIntermediateDirectories: true)
        let empty = MacEngine(home: emptyHome)
        empty.loadUsage()
        try await waitUntil("no history") { !empty.isLoadingUsage }
        try require(empty.agents.allSatisfy { $0.inputTokens == nil && $0.outputTokens == nil },
                    "No history should yield unavailable counters")
    }
}
