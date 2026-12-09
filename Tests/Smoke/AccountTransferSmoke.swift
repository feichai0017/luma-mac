import Foundation
import Darwin

@main struct AccountTransferSmoke {
    static func check(_ ok: Bool, _ message: String) throws {
        if !ok { throw CPAImport.Failure(message) }
    }
    static func record(_ file: URL, provider: String = "codex", email: String = "fixture@example.invalid",
                       suffix: String = "synthetic", extra: [String: Any] = [:]) throws {
        var object: [String: Any] = ["type": provider, "email": email, "access_token": "fixture-" + suffix, "refresh_token": "fixture-refresh",
                                     "disabled": true]
        if provider == "codex" { object["account_id"] = "fixture-tenant" } else {
            object["project_id"] = "sample-project"
            object["antigravity_account_binding"] = "fixture-binding"
        }
        object.merge(extra) { _, value in value }
        try JSONSerialization.data(withJSONObject: object, options: .sortedKeys).write(to: file)
    }

    static func quota() throws -> Data {
        let suite = "org.lumaworkbench.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let privateMark = "PRIVATE-MUST-STAY-LOCAL"
        let metric = AccountMetric(title: privateMark + "已用", value: 42, unit: "%", kind: .percentage,
                                  window: .init(pool: privateMark, position: privateMark, minutes: 300),
                                  resetsAt: Date(timeIntervalSince1970: 2_000_000_000))
        let unknown = AccountMetric(title: privateMark, value: 5, unit: privateMark, kind: .balance)
        var profile = AccountProfile(name: privateMark, provider: .codex, source: .codexLive)
        profile.snapshot = .init(updated: Date(timeIntervalSince1970: 1_900_000_000), metrics: [metric, unknown], notes: [privateMark])
        defaults.set(try JSONEncoder().encode(AccountBookState(profiles: [profile])), forKey: "accountBook.v1")
        defaults.set(true, forKey: AgentQuotaReport.preference)
        try check(try RemoteQuota.report(defaults: defaults).sharing == false, "MCP sharing must not enable remote access")
        defaults.set(true, forKey: RemoteQuota.preference)
        defaults.set(false, forKey: AgentQuotaReport.preference)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(RemoteQuota.report(defaults: defaults))
        let decoded = try RemoteQuota.decode(data)
        try check(decoded.sharing && decoded.partial && decoded.accounts.count == 1 && decoded.accounts[0].metrics.count == 1, "projection coverage")
        try check(decoded.accounts[0].metrics[0].value == 42 && decoded.accounts[0].metrics[0].windowMinutes == 300, "window metric")
        try check(!String(decoding: data, as: UTF8.self).contains(privateMark), "private fields exported")
        for host in ["-V", "host\n", "user@host -p22", "$(false)", "x@y@z"] {
            try check(RemoteQuota.sshArguments(host: host) == nil, "invalid SSH destination")
        }
        try check(RemoteQuota.sshArguments(host: "fixture@my-mac")?.last == "/opt/homebrew/bin/luma-mac-cli agent shared-quota --json", "fixed command")
        return data
    }

    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args == ["wire"] { print(String(decoding: try quota(), as: UTF8.self)); return }
        if args == ["ssh-args"] { print(String(decoding: try JSONEncoder().encode(RemoteQuota.sshArguments(host: "peer")!), as: UTF8.self)); return }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("luma-transfer-" + UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = root.appendingPathComponent("accounts")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let a = root.appendingPathComponent("a.json"), b = root.appendingPathComponent("b.json")
        let c = root.appendingPathComponent("c.json"), d = root.appendingPathComponent("d.json")
        try record(a)
        try fm.copyItem(at: a, to: b)
        try record(c, provider: "antigravity", email: "another@example.invalid")
        try record(d, extra: ["proxy_url": "https://example.invalid"])
        let set = try CPAImport.preview(files: [a,b,c,d], existing: [])
        try check(set.map(\.status) == [.ready,.duplicate,.ready,.invalid], "initial preview")
        try check(set.allSatisfy { $0.record?.payload.isEmpty != false }, "preview retained credential payload")
        if args.count == 2 && args[0] == "--cpa" {
            try await live(binary: URL(fileURLWithPath: args[1]), root: root, rows: [set[0],set[2]], destination: folder)
            return
        }
        let grant = try CPAImport.read(a)
        var profile = AccountProfile(name: "fixture", provider: .codex, source: .manual)
        try grant.checkProfile(profile)
        profile.snapshot = .init(updated: Date(), metrics: [], notes: [],
                                 accountFingerprint: QuotaProfile.codexIdentityFingerprint("different@example.invalid"))
        do { try grant.checkProfile(profile); throw CocoaError(.fileWriteUnknown) } catch is CPAImport.Failure {}
        do { try CPAImport.read(c).checkProfile(profile); throw CocoaError(.fileWriteUnknown) } catch is CPAImport.Failure {}
        do {
            _ = try CPAImport.installGrant(grant.payload, digest: "changed", into: folder, existing: [])
            throw CocoaError(.fileWriteUnknown)
        } catch is CPAImport.Failure {}
        let grantPool = root.appendingPathComponent("grants")
        try fm.createDirectory(at: grantPool, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try check(try CPAImport.installGrant(grant.payload, digest: grant.digest, into: grantPool, existing: []) == .imported, "grant sync")
        try check(try CPAImport.installGrant(grant.payload, digest: grant.digest, into: grantPool, existing: []) == .existing, "grant retry")
        try record(b, suffix: "changed")
        let conflict = try CPAImport.preview(files: [a,b,c], existing: [.init(name:"native.json",provider:"antigravity",email:"ANOTHER@example.invalid",account:nil)])
        try check(conflict.map(\.status) == [.conflict,.conflict,.existing], "conflict or existing")
        try check(try CPAImport.install(set[0], into: folder, existing: []) == .imported, "install")
        try check(try CPAImport.install(set[0], into: folder, existing: []) == .existing, "retry overwrite")
        let target = folder.appendingPathComponent(set[0].record!.destination)
        let bytes = try Data(contentsOf: target)
        let attrs = try fm.attributesOfItem(atPath: target.path)
        try check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600 && bytes == (try CPAImport.read(a)).payload, "integrity")
        try record(c, provider: "antigravity", email: "replacement@example.invalid")
        do { _ = try CPAImport.install(set[2], into: folder, existing: []); throw CocoaError(.fileWriteUnknown) }
        catch is CPAImport.Failure {}
        try fm.removeItem(at: b); try fm.createSymbolicLink(at: b, withDestinationURL: a)
        try check(try CPAImport.preview(files: [b], existing: [])[0].status == .invalid, "symbolic link selection")
        _ = try quota()
        print("PASS opt-in and redacted remote quota, SSH validation, CPA previews, conflict and retry, exact bytes and private permissions.")
    }

    static func live(binary: URL, root: URL, rows: [CPAImport.Row], destination: URL) async throws {
        let port = UInt16.random(in: 20_000...60_000)
        let config = root.appendingPathComponent("managed.yaml")
        let text = """
        config-version: 8
        server:
          host: "127.0.0.1"
          port: \(port)
        management:
          allow-remote: false
          secret-key: "qa-fixture-management"
          disable-control-panel: true
        access:
          api-keys: ["qa-fixture-client"]
        oauth:
          auth-dir: "\(destination.path)"
        """
        try text.write(to: config, atomically: true, encoding: .utf8)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", "(version 1)(allow default)(deny network-outbound)(allow network-outbound (remote ip \"localhost:*\"))",
                             binary.path, "-config", config.path, "-local-model"]
        process.environment = ["HOME":root.path, "TMPDIR":root.path, "PATH":"/usr/bin:/bin", "XDG_CONFIG_HOME":root.path]
        process.currentDirectoryURL = root
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { if process.isRunning { process.terminate() }; process.waitUntilExit() }
        let service = CPAManagedService(process: process, api: try CPALocalAPI(port:port,key:"qa-fixture-client"),
                                       config:config, managementKey:"qa-fixture-management", binary:binary)
        try await service.waitUntilReady()
        for row in rows {
            let list = try await CPAImport.index(service)
            try check(try CPAImport.install(row, into: destination, existing:list) == .imported, "official service import")
        }
        for _ in 0..<25 {
            let latest = try await CPAImport.index(service)
            if rows.allSatisfy({ CPAImport.present($0.record!, in: latest) }) {
                print("PASS official CPA v8 localhost service loaded two disabled synthetic exports and returned both in its credential index.")
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw CPAImport.Failure("Official CPA did not report both fixture accounts")
    }
}
