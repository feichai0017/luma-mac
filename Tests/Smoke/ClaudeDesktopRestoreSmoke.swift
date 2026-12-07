import Darwin
import Foundation

enum ClaudeDesktopRestoreSmoke {
    static func verify(_ root: URL) throws {
        let support = root.appending(path: "isolated-home/Library/Application Support").standardizedFileURL
        let library = support.appending(path: "Claude-3p/configLibrary")
        let native = support.appending(path: "Claude/claude_desktop_config.json"), third = support.appending(path: "Claude-3p/claude_desktop_config.json")
        let meta = library.appending(path: "_meta.json"), personal = library.appending(path: "personal.json")
        let team = library.appending(path: "team.json"), extra = library.appending(path: "extra.json")
        let journal = support.appending(path: "Luma/ClaudeDesktopRestore/restore.json")
        let fs = FileManager.default
        try fs.createDirectory(at: library, withIntermediateDirectories: true)
        try fs.createDirectory(at: native.deletingLastPathComponent(), withIntermediateDirectories: true)
        func write(_ s: String, _ file: URL) throws { try Data(s.utf8).write(to: file) }
        func bytes(_ file: URL) throws -> Data { try Data(contentsOf: file) }
        func assertSame(_ file: URL, _ expected: Data) throws { let current = try bytes(file); precondition(current == expected) }
        func checkMode(_ file: URL, _ mode: Int) throws {
            let actual = try fs.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
            precondition(actual?.intValue == mode)
        }
        func denied(_ body: () throws -> Void) {
            do { try body(); preconditionFailure("Unsafe change was allowed") } catch {}
        }
        let store = ClaudeDesktopRestore(support: support)
        try write("{ \"mcpServers\": {}, \"unrelated\": [false], \"deploymentMode\" : \"1p\" }\n", native)
        precondition(chmod(native.path, 0o640) == 0)
        try write("{\"appliedId\":\"personal\",\"entries\":[{\"id\":\"personal\",\"name\":\"个人\"},{\"id\":\"team\",\"name\":\"团队\",\"unrecognized\":true}]}\n", meta)
        try write("{\"inferenceProvider\":\"gateway\",\"opaqueEncryptedBlob\":\"fixture-user-bound\"}\n", personal)
        try write("{\"inferenceProvider\":\"gateway\",\"inferenceGatewayBaseUrl\":\"https://team.example.invalid\"}\n", team)
        let originalNative = try bytes(native), originalMeta = try bytes(meta), personalBytes = try bytes(personal), teamBytes = try bytes(team)
        let names = try store.profiles().map(\.id)
        precondition(names == ["personal", "team"])
        try store.activate(id: "team")
        let active = try store.receipt()!
        precondition(active.phase == .active && active.after.count == 3 && active.originals.count == 2)
        try checkMode(journal, 0o600)
        try checkMode(journal.deletingLastPathComponent(), 0o700)
        let activeNative = try bytes(native), switched = try JSONSerialization.jsonObject(with: activeNative) as! [String: Any]
        precondition(switched["mcpServers"] != nil && switched["deploymentMode"] as? String == "3p")
        try assertSame(personal, personalBytes); try assertSame(team, teamBytes)
        denied { try store.activate(id: "personal") }
        let activeThird = try bytes(third)
        try write("{\"external\":true}\n", third)
        denied { try store.restore() }
        try assertSame(native, activeNative)
        try activeThird.write(to: third)
        // Previously completed one target, then the application stopped. Reopen and finish exactly once.
        var interrupted = try store.receipt()!
        interrupted.phase = .restoring
        try JSONEncoder().encode(interrupted).write(to: journal)
        try originalNative.write(to: native)
        try ClaudeDesktopRestore(support: support).restore()
        try assertSame(native, originalNative); try assertSame(meta, originalMeta)
        precondition(!fs.fileExists(atPath: journal.path) && !fs.fileExists(atPath: third.path))
        try checkMode(native, 0o640)

        // Exercise the official import path, including opaque bytes altered by Desktop,
        // a new profile, a removed profile, and a separate future profile not in this transaction.
        try store.capture()
        try write("{\"deploymentMode\":\"3p\"}", native)
        try write("{\"appliedId\":\"extra\",\"entries\":[{\"id\":\"extra\"}]}", meta)
        try write("{\"inferenceProvider\":\"gateway\",\"encryptedByNativeDesktop\":\"fixture-v2\"}", extra)
        try fs.removeItem(at: personal)
        let reviewed = try store.review()
        precondition(reviewed.paths.count == 4)
        try write("{\"encryptedByNativeDesktop\":\"changed-after-review\"}", extra)
        denied { try store.register(reviewed) }
        try store.register(store.review())
        let future = library.appending(path: "future.json")
        try write("{\"createdLater\":true}", future)
        try ClaudeDesktopRestore(support: support).restore()
        try assertSame(native, originalNative); try assertSame(meta, originalMeta); try assertSame(personal, personalBytes)
        try assertSame(team, teamBytes)
        precondition(!fs.fileExists(atPath: extra.path) && fs.fileExists(atPath: future.path))
        try store.capture(); try store.discard()
        precondition(!fs.fileExists(atPath: journal.path))

        // Desktop often writes unrelated preferences on quit. Restoring a direct switch
        // must retain those values while restoring the saved deployment mode.
        try store.activate(id: "team")
        var withEdit = try JSONSerialization.jsonObject(with: bytes(native)) as! [String: Any]
        withEdit["newPreference"] = "kept"; try JSONSerialization.data(withJSONObject: withEdit).write(to: native)
        let merges = try store.restore()
        let merged = try JSONSerialization.jsonObject(with: bytes(native)) as! [String: Any]
        precondition(merges == 1 && merged["newPreference"] as? String == "kept" && merged["deploymentMode"] as? String == "1p")
        try assertSame(meta, originalMeta)

        // A changed root/leaf or forged receipt must never direct writes outside the known files.
        let link = library.appending(path: "link.json")
        try fs.createSymbolicLink(at: link, withDestinationURL: team)
        denied { try store.capture() }; try fs.removeItem(at: link)
        let hard = library.appending(path: "hard.json"); try fs.linkItem(at: team, to: hard)
        denied { try store.capture() }; try fs.removeItem(at: hard)
        try store.capture()
        var forged = try store.receipt()!; forged.after["../../arbitrary"] = "absent"
        try JSONEncoder().encode(forged).write(to: journal)
        denied { try store.restore() }
        try assertSame(team, teamBytes)
        print("PASS Desktop direct profile activation and official-import checkpoints, encrypted opaque bytes, original absence/mode, receipt permissions, crash resume, conflict preflight, stale approval, unrelated file preservation and unsafe path rejection.")
    }
}
