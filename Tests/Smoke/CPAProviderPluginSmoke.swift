import CryptoKit
import Foundation

@main struct CPAProviderPluginSmoke {
    static let registry = CPAProviderPluginConfig.registry
    static let id = "gemini-cli"

    static func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value, options: .withoutEscapingSlashes) }
    static func row(_ id: String, installed: Bool) -> [String: Any] {
        ["id":id, "store_id":"official/" + id, "source_id":"official", "source_url":registry,
         "name": "Gemini CLI", "author":"fixture", "tags":["Provider"], "version":"1.0.0",
         "configured":installed, "installed":installed, "installed_source_id":installed ? "official" : "",
         "install_source_status":installed ? "matched" : ""]
    }
    static var manifest: [String: Any] {
        ["id":id, "version":"1.0.0", "source-id":"official", "source-url":registry, "name":"Gemini CLI", "source-name":"Official"]
    }

    static func catalog(_ rows: [[String: Any]]) throws -> Data {
        try json(["sources":[["id":"official","url":registry]], "plugins":rows])
    }
    static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments.count > 2 {
            do {
                try await native(root: root, binary: URL(fileURLWithPath: CommandLine.arguments[2]),
                                 live: ["--live-store", "--live-load", "--catalog"].contains(CommandLine.arguments.last ?? ""))
            } catch {
                FileHandle.standardError.write(Data(("CPA integration: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        var installed = false, acknowledged = true, storeOK = true, matchingManifest = true, mutations = 0
        var listed = true, enabled = true, reject = false, dropReply = false
        let client = CPAProviderPlugins(root: root) { method, path, data in
            switch (method, path) {
            case ("GET", "/plugins"):
                return try json(["plugins":installed ? [["id":id, "effective_enabled":enabled, "enabled":enabled, "registered": true, "configured":true, "path":"fixture"]] : []])
            case ("GET", "/plugins/store"):
                guard storeOK else { throw CPAPluginIssue("offline") }
                var copy = row("other", installed: false)
                copy["source_url"] = "https://example.invalid/registry"
                var utility = row("utility", installed: false)
                utility["tags"] = ["Management"]
                var bad = row("../untrusted", installed: false)
                bad["tags"] = ["Provider"]
                return try catalog((listed ? [row(id, installed: installed)] : []) + [copy, utility, bad])
            case ("POST", "/plugins/store/" + id + "/install?source=official"):
                precondition(!installed && (try? JSONDecoder().decode([String:String].self, from: data ?? Data())["version"]) == "1.0.0")
                mutations += 1
                if acknowledged { installed = true }
                return try json(["status":"installed","source_id":"official","source_url":registry,"id":id])
            case ("GET", "/config/plugins/configs/" + id + "/store"):
                return try json(matchingManifest ? manifest : ["id":id,"source-id":"other"])
            case ("PUT", "/config/plugins/configs/" + id + "/enabled"):
                guard !reject else { throw CPAPluginIssue("fixture rejected") }
                enabled = try JSONDecoder().decode(Bool.self, from: data!)
                if dropReply { throw CPAPluginIssue("dropped response") }
                return try json(["status":"ok"])
            case ("GET", "/config/plugins/configs/" + id + "/enabled"):
                return try JSONEncoder().encode(enabled)
            case ("DELETE", "/plugins/" + id):
                installed = false
                mutations += 1
                return try json(["status":"deleted","id":id])
            default: preconditionFailure("unexpected route")
            }
        }
        let first = try await client.snapshot()
        let selected = first.entries.first!
        precondition(first.entries.count == 1 && first.installed.isEmpty && selected.installable)
        try await client.change(.install(selected))
        let current = try await client.snapshot()
        precondition(current.installed.count == 1 && current.installed[0].managed)
        let persisted = try CPAProviderPluginConfig.section(in: root)
        precondition(persisted.contains(registry) && persisted.contains("provider-plugins"))
        // 0.15 manifests have no wrapper. Changing one now preserves the selected state.
        let file = root.appendingPathComponent("provider-plugin-configs.json")
        try json([id:manifest]).write(to: file, options: .atomic)
        storeOK = false
        reject = true
        do { try await client.change(.setEnabled(current.installed[0], false)); preconditionFailure() } catch {}
        let afterFailure = try CPAProviderPluginConfig.section(in: root)
        precondition(afterFailure.contains(#""enabled":true,"store""#))
        reject = false
        dropReply = true
        try await client.change(.setEnabled(current.installed[0], false))
        let paused = try await client.installedList()[0]
        let section = try CPAProviderPluginConfig.section(in: root)
        precondition(paused.registered && !paused.effective_enabled && paused.status == "已停用")
        precondition(section.contains(#""enabled":false,"store""#))
        dropReply = false
        try await client.change(.setEnabled(paused, true))
        precondition(enabled)
        matchingManifest = false
        do { try await client.change(.remove(current.installed[0])); preconditionFailure() } catch {}
        precondition(mutations == 1)
        matchingManifest = true
        try await client.change(.remove(current.installed[0]))
        let cleared = try CPAProviderPluginConfig.section(in: root)
        precondition(mutations == 2 && !cleared.contains(registry))
        installed = true
        storeOK = false
        let offline = try await client.snapshot()
        precondition(offline.installed.count == 1 && offline.entries.isEmpty && offline.storeIssue != nil)
        storeOK = true
        listed = false
        let empty = try await client.snapshot()
        precondition(empty.entries.isEmpty && empty.storeIssue == nil)
        do { try await client.change(.remove(offline.installed[0])); preconditionFailure() } catch {}
        precondition(mutations == 2)
        listed = true
        installed = false
        acknowledged = false
        do { try await client.change(.install(selected)); preconditionFailure() } catch {}
        let closed = CPAProviderPlugins.local(port: 1, key: "fixture", root: root) { false }
        do { _ = try await closed.snapshot(); preconditionFailure() }
        catch let error as CPAPluginIssue { precondition(error.message.contains("栖光")) }
        print("PASS official Provider filtering, selected install/removal, provenance checks, postcondition failure, offline/empty store, listener ownership.")
    }

    static func verifyLibrary(_ file: URL) throws {
        let digest = SHA256.hash(data: try Data(contentsOf: file)).map { String(format:"%02x",$0) }.joined()
        guard digest == "27132d2ea65b6c97d5d1b4a23d86b165e670edf63b19ea1c7295c15a5fd21e93" else {
            throw CPAPluginIssue("Unverified native plugin build; stopping before execution.")
        }
        print("Verified official Gemini CLI arm64 library SHA-256 " + digest)
    }

    static func native(root: URL, binary: URL, live: Bool) async throws {
        let fm = FileManager.default
        let pluginDir = root.appendingPathComponent("provider-plugins")
        try fm.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let fakeFile = pluginDir.appendingPathComponent(id + "-v1.0.0.dylib")
        let cached = CommandLine.arguments.contains("--verified-library")
        let load = cached || CommandLine.arguments.last == "--live-load"
        if cached {
            let library = URL(fileURLWithPath: CommandLine.arguments.last!)
            try fm.copyItem(at: library, to: fakeFile)
            try verifyLibrary(fakeFile)
            try CPAProviderPluginConfig.save(manifest, id: id, root: root)
        } else if !live {
            try Data("non-executable placeholder".utf8).write(to: fakeFile)
            try CPAProviderPluginConfig.save(manifest, id: id, root: root)
        }
        for iteration in (cached ? 1 : 0)..<(load ? 5 : 3) {
            let online = live && (!load || iteration == 0)
            let port = UInt16.random(in: 32768...64000)
            let config = root.appendingPathComponent("run-\(iteration).yaml")
            var plugins = try CPAProviderPluginConfig.section(in: root)
            if online {
                let flow = Data(plugins.trimmingCharacters(in: .whitespacesAndNewlines).dropFirst("plugins: ".count).utf8)
                var object = try JSONSerialization.jsonObject(with: flow) as! [String: Any]
                object["enabled"] = false // Exercise the actual artifact download without loading native code.
                plugins = "\nplugins: " + String(decoding: try json(object), as: UTF8.self) + "\n"
            }
            let yaml = """
            config-version: 8
            server: {host: "127.0.0.1", port: \(port)}
            management: {allow-remote: false, secret-key: "fixture-admin", disable-control-panel: true}
            oauth: {auth-dir: "\(root.path)/accounts"}
            access: {api-keys: ["fixture-client"]}
            """ + plugins
            try Data(yaml.utf8).write(to: config)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
            let home = FileManager.default.homeDirectoryForCurrentUser.path
            precondition(!root.path.hasPrefix(home) && !binary.path.hasPrefix(home))
            var profile = #"(version 1)(allow default)(deny file-read* (subpath "\#(home)"))(deny file-write*)(allow file-write* (subpath "\#(root.path)") (literal "/dev/null"))"#
            if !online { profile += #"(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))"# }
            process.arguments = ["-p", profile, binary.path,"-config",config.path,"-local-model"]
            process.environment = ["HOME": root.path, "TMPDIR":root.path,"PATH":"/usr/bin:/bin:/usr/sbin:/sbin","XDG_CONFIG_HOME":root.path]
            process.currentDirectoryURL = root
            let log = root.appendingPathComponent("fixture-" + String(iteration) + ".log")
            fm.createFile(atPath: log.path, contents: nil)
            let diagnostics = try FileHandle(forWritingTo: log)
            defer { try? diagnostics.close() }
            process.standardOutput = diagnostics
            process.standardError = diagnostics
            try process.run()
            defer { if process.isRunning { process.terminate(); process.waitUntilExit() } }
            func owned() -> Bool {
                guard process.isRunning else { return false }
                let p = Process(), output = Pipe()
                p.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
                p.arguments = ["-nP","-a","-p",String(process.processIdentifier),"-iTCP:" + String(port),"-sTCP:LISTEN","-Fn"]
                p.standardOutput = output; p.standardError = FileHandle.nullDevice
                guard (try? p.run()) != nil else { return false }
                let data = output.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
                return String(decoding:data,as:UTF8.self).split(whereSeparator: \.isNewline).contains("n127.0.0.1:" + String(port))
            }
            for _ in 0..<80 {
                if owned() { break }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard owned() else {
                let lines = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
                throw CPAPluginIssue("Isolated official CPA did not listen. " + String(lines.suffix(800)))
            }
            let local = CPAProviderPlugins.local(port: port, key: "fixture-admin", root: root, ownsListener: owned)
            let native = try await local.snapshot()
            if load && iteration > 0 {
                guard iteration != 4 else {
                    precondition(native.installed.isEmpty)
                    print("PASS empty restart after official removal.")
                    continue
                }
                guard let row = native.installed.first(where: { $0.id == id && $0.managed }) else {
                    throw CPAPluginIssue("Official provider missing after restart")
                }
                print("Restart \(iteration): \(row.id) \(row.metadata?.version ?? "-"), registered=\(row.registered), enabled=\(row.enabled), effective_enabled=\(row.effective_enabled)")
                switch iteration {
                case 1:
                    precondition(row.registered && row.effective_enabled && row.metadata?.version == "1.0.0")
                    try await local.change(.setEnabled(row, false))
                case 2:
                    precondition(!row.enabled && !row.effective_enabled)
                    try await local.change(.setEnabled(row, true))
                default:
                    precondition(row.registered && row.effective_enabled)
                    try await local.change(.remove(row))
                }
                continue
            }
            if live {
                if let issue = native.storeIssue { throw CPAPluginIssue(issue) }
                guard let official = native.entries.first(where: { $0.id == id }) else { throw CPAPluginIssue("Official catalog did not list Gemini CLI") }
                switch iteration {
                case 0:
                    print("Official v8 catalog returned \(native.entries.count) provider entries; selected \(id).")
                    if CommandLine.arguments.last == "--catalog" { return }
                    try await local.change(.install(official))
                    if load {
                        // Pin the independently verified arm64 v1.0.0 release library before executing it.
                        let contents = fm.enumerator(at: pluginDir, includingPropertiesForKeys: [.isRegularFileKey])!
                        let files = contents.compactMap { $0 as? URL }.filter { $0.pathExtension == "dylib" }
                        guard files.count == 1, files[0].resolvingSymlinksInPath().path == files[0].path else {
                            throw CPAPluginIssue("Unexpected native plugin files")
                        }
                        try verifyLibrary(files[0])
                    }
                case 1:
                    precondition(native.installed.contains { $0.id == id && !$0.effective_enabled })
                    try await local.change(.remove(native.installed[0]))
                default: precondition(native.installed.isEmpty)
                }
                continue
            }
            precondition(native.storeIssue != nil)
            if iteration == 0 {
                precondition(native.installed.map(\.id) == [id])
            } else if iteration == 1 {
                precondition(native.installed.map(\.id) == [id])
                try await local.change(.remove(native.installed[0]))
                precondition(!fm.fileExists(atPath: fakeFile.path))
            } else { precondition(native.installed.isEmpty) }
        }
        if load { print("PASS real native provider registration, stop, persisted stop, re-enable, restart, remove."); return }
        print(live ? "PASS official live catalog, download, install, restart, removal and empty restart with native code loading disabled." :
                    "PASS official CPA v8 authenticated discovery, offline store, selected removal of an inert library, durable config, verified restart; external network blocked.")
    }
}
