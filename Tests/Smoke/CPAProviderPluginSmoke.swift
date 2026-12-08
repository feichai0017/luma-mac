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
                                 live: ["--live-store", "--catalog"].contains(CommandLine.arguments.last ?? ""))
            } catch {
                FileHandle.standardError.write(Data(("CPA integration: " + error.localizedDescription + "\n").utf8))
                exit(1)
            }
            return
        }
        var installed = false, acknowledged = true, storeOK = true, matchingManifest = true, mutations = 0
        var listed = true
        let client = CPAProviderPlugins(root: root) { method, path, data in
            switch (method, path) {
            case ("GET", "/plugins"):
                return try json(["plugins":installed ? [["id":id, "effective_enabled":true]] : []])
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
        try await client.change(.install, selected: selected)
        let current = try await client.snapshot()
        precondition(current.installed.count == 1 && current.entries[0].removable)
        let persisted = try CPAProviderPluginConfig.section(in: root)
        precondition(persisted.contains(registry) && persisted.contains("provider-plugins"))
        matchingManifest = false
        do { try await client.change(.remove, selected: current.entries[0]); preconditionFailure() } catch {}
        precondition(mutations == 1)
        matchingManifest = true
        try await client.change(.remove, selected: current.entries[0])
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
        do { try await client.change(.remove, selected: selected); preconditionFailure() } catch {}
        precondition(mutations == 2)
        listed = true
        installed = false
        acknowledged = false
        do { try await client.change(.install, selected: selected); preconditionFailure() } catch {}
        let closed = CPAProviderPlugins.local(port: 1, key: "fixture", root: root) { false }
        do { _ = try await closed.snapshot(); preconditionFailure() }
        catch let error as CPAPluginIssue { precondition(error.message.contains("栖光")) }
        print("PASS official Provider filtering, selected install/removal, provenance checks, postcondition failure, offline/empty store, listener ownership.")
    }

    static func native(root: URL, binary: URL, live: Bool) async throws {
        let fm = FileManager.default
        let pluginDir = root.appendingPathComponent("provider-plugins")
        try fm.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let fakeFile = pluginDir.appendingPathComponent(id + "-v1.0.0.dylib")
        if !live {
            try Data("non-executable placeholder".utf8).write(to: fakeFile)
            try CPAProviderPluginConfig.save(manifest, id: id, root: root)
        }
        for iteration in 0..<3 {
            let port = UInt16.random(in: 32768...64000)
            let config = root.appendingPathComponent("run-\(iteration).yaml")
            var plugins = try CPAProviderPluginConfig.section(in: root)
            if live {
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
            let profile: String
            if live {
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                precondition(!root.path.hasPrefix(home) && !binary.path.hasPrefix(home))
                profile = #"(version 1)(allow default)(deny file-read* (subpath "\#(home)"))(deny file-write*)(allow file-write* (subpath "\#(root.path)") (literal "/dev/null"))"#
            } else {
                profile = #"(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip "localhost:*"))"#
            }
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
            if live {
                if let issue = native.storeIssue { throw CPAPluginIssue(issue) }
                guard let official = native.entries.first(where: { $0.id == id }) else { throw CPAPluginIssue("Official catalog did not list Gemini CLI") }
                switch iteration {
                case 0:
                    print("Official v8 catalog returned \(native.entries.count) provider entries; selected \(id).")
                    if CommandLine.arguments.last == "--catalog" { return }
                    try await local.change(.install, selected: official)
                case 1:
                    precondition(native.installed.contains { $0.id == id && !$0.effective_enabled })
                    try await local.change(.remove, selected: official)
                default: precondition(native.installed.isEmpty)
                }
                continue
            }
            precondition(native.storeIssue != nil)
            if iteration == 0 {
                precondition(native.installed.map(\.id) == [id])
            } else if iteration == 1 {
                precondition(native.installed.map(\.id) == [id])
                // The registry remains offline. Only its listing is supplied by the fixture.
                // Source, installed files, deletion, config save and confirmations use the real binary.
                let combined = CPAProviderPlugins(root: root) { method, path, data in
                    if path == "/plugins/store" { return try catalog([row(id, installed: true)]) }
                    return try await local.send(method, path, data)
                }
                let snap = try await combined.snapshot()
                try await combined.change(.remove, selected: snap.entries[0])
                precondition(!fm.fileExists(atPath: fakeFile.path))
            } else { precondition(native.installed.isEmpty) }
        }
        print(live ? "PASS official live catalog, download, install, restart, removal and empty restart with native code loading disabled." :
                    "PASS official CPA v8 authenticated discovery, offline store, selected removal of an inert library, durable config, verified restart; external network blocked.")
    }
}
