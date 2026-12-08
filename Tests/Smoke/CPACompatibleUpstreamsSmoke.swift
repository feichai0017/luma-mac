import Foundation

private final class FakeKeys: CPACompatibleSecrets {
    var keys: [UUID: String] = [:]
    var failInsert = false
    var failRemove = false
    func insert(_ value: String, id: UUID) throws {
        guard !failInsert else { throw GatewayPoolError("synthetic write failure") }
        keys[id] = value
    }
    func read(_ id: UUID) throws -> String {
        guard let key = keys[id] else { throw GatewayPoolError("synthetic missing secret") }
        return key
    }
    func remove(_ id: UUID) throws {
        if failRemove { throw GatewayPoolError("synthetic Keychain lock") }
        keys[id] = nil
    }
}

@main enum CPACompatibleUpstreamsSmoke {
    static func check(_ success: Bool) throws {
        guard success else { throw GatewayPoolError("CPA upstream fixture mismatch") }
    }
    static func fails(_ operation: () throws -> Void) throws {
        do { try operation() } catch { return }
        throw GatewayPoolError("Invalid upstream operation was accepted")
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("isolated")
        let keys = FakeKeys(), store = CPACompatibleStore(root: root, secrets: keys)
        var upstream = CPACompatibleUpstream(name: "fixture", base: "http://127.0.0.1:9/v1", models: ["fixture/alpha", "fixture-beta"])
        let secret = "fixture-sensitive-value"
        try store.save(upstream, newKey: secret, expected: nil)
        let initial = try store.snapshot()
        try check(initial.upstreams.count == 1 && initial.upstreams.first?.models == upstream.models && keys.keys.count == 1)
        let index = root.appendingPathComponent("compatible-upstreams.json")
        try check(!(try Data(contentsOf: index)).contains(Data(secret.utf8)))
        try check((try FileManager.default.attributesOfItem(atPath: index.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        try fails { try store.remove(upstream.id, expected: nil) }
        for url in ["http://example.invalid/v1", "https://user:secret@example.invalid/v1", "https://example.invalid/v1?key=secret", "https://example.invalid/../v1"] {
            var invalid = upstream; invalid.base = url
            try fails { try store.save(invalid, newKey: secret, expected: initial.revision) }
        }
        var moved = upstream; moved.base = "https://fixture.invalid/v1"
        try fails { try store.save(moved, newKey: "", expected: initial.revision) }
        for models in [[""], ["a/../b"], ["bad\nfield"], ["duplicate", "duplicate"]] {
            var invalid = upstream; invalid.models = models
            try fails { try store.save(invalid, newKey: "", expected: initial.revision) }
        }
        keys.failInsert = true
        try fails { try store.save(upstream, newKey: "replacement", expected: initial.revision) }
        keys.failInsert = false
        try check(try store.snapshot().revision == initial.revision && Array(keys.keys.values) == [secret])
        upstream.name = "updated"
        try store.save(upstream, newKey: "", expected: initial.revision)
        let revision = try store.snapshot().revision
        let duplicate = CPACompatibleUpstream(name: "alternate", base: "https://fixture.invalid", models: ["fixture-beta"])
        try fails { try store.save(duplicate, newKey: "other", expected: revision) }
        let held = try store.lease()
        try fails { try store.save(upstream, newKey: "", expected: revision) }
        try held.close()
        try check(try store.section().contains("openai-compatibility"))
        if CommandLine.arguments.count == 4 {
            let binary = URL(fileURLWithPath: CommandLine.arguments[2])
            guard let port = UInt16(CommandLine.arguments[3]) else { throw GatewayPoolError("invalid port") }
            try await restart(root: root, binary: binary, port: port, keys: keys, upstream: upstream, revision: revision)
        }
        keys.failRemove = true
        try fails { try store.save(upstream, newKey: "replacement", expected: revision) }
        keys.failRemove = false
        let retry = try store.lease()
        try store.recoverKeyChange()
        try retry.close()
        try check(Array(keys.keys.values) == ["replacement"])
        try store.remove(upstream.id, expected: try store.snapshot().revision)
        try check(try store.snapshot().upstreams.isEmpty && keys.keys.isEmpty && store.section().isEmpty)
        print("PASS compatible upstream edits, validation, revision/lease conflicts, key rotation, deletion and private storage")
    }
    private static func restart(root: URL, binary: URL, port: UInt16, keys: FakeKeys, upstream: CPACompatibleUpstream, revision: UUID?) async throws {
        let fm = FileManager.default, store = CPAReleaseStore(root: root)
        let installed = CPAInstalled(tag: "v8.1.18", digest: CPARelease.hash(try Data(contentsOf: binary, options: .mappedIfSafe)))
        let folder = root.appendingPathComponent(installed.tag + "-" + installed.digest)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try fm.copyItem(at: binary, to: folder.appendingPathComponent("cli-proxy-api"))
        try JSONEncoder().encode(CPAInstallation(current: installed)).write(to: store.stateURL)
        let old = root.appendingPathComponent("managed.yaml")
        try Data("external untouched".utf8).write(to: old)
        for _ in 0..<2 {
            let child = try CPAManagedService.launch(store: store, port: port, diagnostics: .standardError, compatibleSecrets: keys)
            do {
                try await child.waitUntilReady()
                try check(try await Set(child.api.models()) == Set(upstream.models))
                let contents = try String(contentsOf: child.config, encoding: .utf8)
                try check(contents.contains("plugins:") && contents.contains("openai-compatibility") && contents.contains("fixture-sensitive-value"))
                try check((try fm.attributesOfItem(atPath: child.config.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600)
                try fails { try CPACompatibleStore(root: root, secrets: keys).remove(upstream.id, expected: revision) }
            } catch { child.stop(); child.process.waitUntilExit(); throw error }
            child.stop(); child.process.waitUntilExit()
            for _ in 0..<100 where fm.fileExists(atPath: child.config.path) { try await Task.sleep(for: .milliseconds(30)) }
            try check(!fm.fileExists(atPath: child.config.path))
        }
        try check(try String(contentsOf: old, encoding: .utf8) == "external untouched")
        print("PASS official CPA v8.1.18 loopback catalog after two launches; zero inference and no real accounts")
    }
}
