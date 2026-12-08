import Darwin
import Foundation

@main enum DiscoveryInventorySmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).standardizedFileURL
        let apps = home.appendingPathComponent("Applications")
        let prefix = home.appendingPathComponent("brew")
        let bin = prefix.appendingPathComponent("bin")
        let auth = home.appendingPathComponent("custom/codex/auth.json")
        let env = ["CODEX_HOME": auth.deletingLastPathComponent().path]
        let inventory = AgentDiscoveryInventory(home: home, environment: env, systemBins: [bin], applicationDirectories: [apps])
        func makeFile(_ path: URL, _ bytes: String = "fixture", mode: Int16 = 0o700) throws {
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(bytes.utf8).write(to: path, options: .atomic)
            precondition(chmod(path.path, mode_t(mode)) == 0)
        }
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try makeFile(home.appendingPathComponent(".codex/sessions/old.jsonl"))
        try makeFile(home.appendingPathComponent(".aider.conf.yml"))
        try makeFile(bin.appendingPathComponent("crush"), mode: 0o600)
        try fm.createDirectory(at: bin.appendingPathComponent("aider"), withIntermediateDirectories: true)
        try makeFile(apps.appendingPathComponent("OpenCode.app/partial"))
        try makeFile(home.appendingPathComponent("project/node_modules/.bin/qwen"))
        precondition(inventory.installed().isEmpty)
        try fm.removeItem(at: bin.appendingPathComponent("aider"))
        // An inherited project toolchain must not become an unattended account command.
        let pathHome = home.appendingPathComponent("path-test")
        let projectBin = pathHome.appendingPathComponent("project/node_modules/.bin")
        let virtualBin = pathHome.appendingPathComponent("project/.venv/bin")
        let publicBin = pathHome.appendingPathComponent("shared-bin")
        let safeBin = pathHome.appendingPathComponent("tools/bin")
        for unsafe in [projectBin, virtualBin, publicBin] {
            try makeFile(unsafe.appendingPathComponent("claude"), "#!/bin/sh\ntouch \"$HOME/executed-unsafe\"\nexit 1\n")
        }
        precondition(chmod(publicBin.path, 0o777) == 0)
        let launcher = pathHome.appendingPathComponent("npm/lib/node_modules/@anthropic-ai/command")
        try makeFile(launcher, "#!/bin/sh\n/usr/bin/touch \"$HOME/executed-private\"\n/usr/bin/printf '%s' '{\"loggedIn\":true,\"email\":\"fixture@example.test\"}'\n")
        try fm.createDirectory(at: safeBin, withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: safeBin.appendingPathComponent("claude"), withDestinationURL: launcher)
        let probeEnv = ["PATH":[projectBin,virtualBin,publicBin,safeBin].map(\.path).joined(separator: ":")]
        precondition(DefaultClientSwitch.discoveryEnvironment(probeEnv)["PATH"] == safeBin.path)
        let manual = try DefaultClientSwitch(home: pathHome, environment: probeEnv).executable(.claude)
        precondition(manual.deletingLastPathComponent().path == projectBin.path)
        let account = try AccountAutoSetup(home: pathHome, environment: probeEnv).observeForDiscovery(.claude)
        precondition(account.count == 1 && fm.fileExists(atPath: pathHome.appendingPathComponent("executed-private").path))
        precondition(!fm.fileExists(atPath: pathHome.appendingPathComponent("executed-unsafe").path))
        // A valid executable with an unrelated bundle identifier must not look like the client named by the directory.
        let wrongBundle = apps.appendingPathComponent("Goose.app/Contents")
        let info: [String:String] = ["CFBundlePackageType":"APPL","CFBundleIdentifier":"test.unrelated","CFBundleExecutable":"Goose"]
        try makeFile(wrongBundle.appendingPathComponent("MacOS/Goose"))
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: wrongBundle.appendingPathComponent("Info.plist"))
        precondition(!inventory.installed(only: [.goose]).contains(.goose))
        let nvm = home.appendingPathComponent(".nvm/versions/node/v24.1.0/bin")
        try makeFile(nvm.appendingPathComponent("claude"))
        precondition(tryCheckCLI(DefaultClientSwitch(home: home, environment: env), nvm))
        let uv = home.appendingPathComponent(".local/bin")
        try makeFile(uv.appendingPathComponent("codex"))
        try makeFile(auth, "one", mode: 0)
        let wrongGoose = prefix.appendingPathComponent("Cellar/goose/3.29/bin/goose")
        try makeFile(wrongGoose)
        try fm.createSymbolicLink(at: bin.appendingPathComponent("goose"), withDestinationURL: wrongGoose)
        precondition(inventory.installed() == [.claude, .codex])
        let realGoose = prefix.appendingPathComponent("Cellar/block-goose-cli/1.0/bin/goose")
        try makeFile(realGoose)
        try fm.removeItem(at: bin.appendingPathComponent("goose"))
        try fm.createSymbolicLink(at: bin.appendingPathComponent("goose"), withDestinationURL: realGoose)
        precondition(inventory.installed(only: [.goose, .codex]) == [.goose, .codex])
        precondition(inventory.installed(only: []).isEmpty)
        let fake = home.appendingPathComponent("Library/Application Support/Luma/ClientDefaults/bin/opencode")
        try makeFile(fake)
        try fm.createSymbolicLink(at: bin.appendingPathComponent("opencode"), withDestinationURL: fake)
        precondition(!inventory.installed().contains(.opencode))

        var reports = [Set<AgentDiscoveryClient>]()
        let watcher = inventory.watch(selected: [.codex, .opencode], discoverNew: true) { reports.append($0) }
        precondition(watcher != nil)
        try await Task.sleep(nanoseconds: 1_000_000_000)
        precondition(reports.isEmpty)
        func waitFor(_ client: AgentDiscoveryClient) async throws {
            for _ in 0..<40 {
                if reports.contains(where: { $0.contains(client) }) { reports.removeAll(); return }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            fatalError("missed vnode notification for " + client.rawValue)
        }
        let stagedApp = home.appendingPathComponent("staging/DeepSeek Harness.app")
        let harnessInfo = ["CFBundlePackageType":"APPL","CFBundleExecutable":"Harness","CFBundleIdentifier":"com.deepseek.dsh"]
        try makeFile(stagedApp.appendingPathComponent("Contents/MacOS/Harness"))
        try PropertyListSerialization.data(fromPropertyList: harnessInfo, format: .xml, options: 0)
            .write(to: stagedApp.appendingPathComponent("Contents/Info.plist"))
        try fm.moveItem(at: stagedApp, to: apps.appendingPathComponent("DeepSeek Harness.app"))
        try await waitFor(.harness)
        try makeFile(home.appendingPathComponent(".npm-global/bin/qwen"))
        try await waitFor(.qwen)
        try fm.removeItem(at: home.appendingPathComponent(".npm-global/bin/qwen"))
        try await waitFor(.qwen)
        try makeFile(auth, "other", mode: 0)
        try await waitFor(.codex)
        let selection = home.appendingPathComponent("Library/Application Support/Luma/ClientDefaults/codex.selection")
        let id = UUID()
        try makeFile(selection, id.uuidString.lowercased() + "\n-\n/test/binary\n", mode: 0o600)
        try await waitFor(.codex)
        let managed = home.appendingPathComponent("Library/Application Support/Luma/QuotaProfiles/" + id.uuidString.lowercased() + "/auth.json")
        try makeFile(managed, "managed", mode: 0)
        try await waitFor(.codex)
        for _ in 0..<8 {
            try makeFile(home.appendingPathComponent(".local/share/opencode/opencode.db-wal"))
            try makeFile(home.appendingPathComponent(".codex/sessions/new.jsonl"))
            try makeFile(home.appendingPathComponent(".claude/.credentials.json"), mode: 0)
        }
        try await Task.sleep(nanoseconds: 1_400_000_000)
        precondition(reports.isEmpty)
        watcher?.stop()
        try makeFile(bin.appendingPathComponent("aider"))
        try await Task.sleep(nanoseconds: 850_000_000)
        precondition(reports.isEmpty)
        if let binary = ProcessInfo.processInfo.environment["OPENCODE_V2_BIN"] {
            let isolated = home.appendingPathComponent("opencode-2-home")
            let installed = isolated.appendingPathComponent(".local/bin/opencode")
            try fm.createDirectory(at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
            try fm.createSymbolicLink(at: installed, withDestinationURL: URL(fileURLWithPath: binary))
            let setup = AccountAutoSetup(home: isolated, environment: [:])
            func inspect() throws {
                do { _ = try setup.observeForDiscovery(.opencode) }
                catch AccountAutoSetup.Issue.signedOut { return }
            }
            try inspect()  // Let the official CLI initialize its standalone database.
            var idle = [Set<AgentDiscoveryClient>]()
            let real = AgentDiscoveryInventory(home: isolated, environment: [:], systemBins: [], applicationDirectories: [])
                .watch(selected: [.opencode], discoverNew: false) { idle.append($0) }
            try await Task.sleep(nanoseconds: 850_000_000)
            for _ in 0..<2 {
                try inspect()
                try await Task.sleep(nanoseconds: 800_000_000)
            }
            real?.stop()
            precondition(idle.isEmpty, "OpenCode's own status queries triggered repeated probes")
            print("PASS real OpenCode 2.x status queries in an isolated home produced zero watcher callbacks")
        }
        print("PASS install evidence, package bin discovery, scoped identity metadata, atomic account replacement, new bin directories, uninstall, SQLite noise and stopped watcher")
    }

    private static func tryCheckCLI(_ defaults: DefaultClientSwitch, _ expected: URL) -> Bool {
        (try? defaults.executable(.claude).path) == expected.appendingPathComponent("claude").path
    }
}
