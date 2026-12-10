import Darwin
import Foundation

@main struct DefaultClientSmoke {
    static func main() throws {
        let fm = FileManager.default
        let args = CommandLine.arguments
        let home = URL(fileURLWithPath:args[1]).appendingPathComponent("Test user's home").standardizedFileURL
        let store = DefaultClientSwitch(home:home,environment:[:])
        if args.count == 3 && args[2] == "native-opencode2" {
            let nativeHome = URL(fileURLWithPath: args[1])
            let native = DefaultClientSwitch(home: nativeHome)
            let settings = AccountAutoSetup(home: nativeHome)
            let links = try settings.observe(.opencode)
            let accounts = try native.nativeAccounts()
            let pair = accounts.filter { $0.provider == "openai" }
            guard pair.count == 2, pair[0].active, links.count == pair.count, Set(links.map(\.binding)).count == 2 else {
                throw NSError(domain: "Expected two synthetic OpenCode identities", code: 1)
            }
            let switched = try native.switchNative(pair[1], expecting: pair[0].key)
            let after = try settings.observe(.opencode)
            guard switched.first?.id == pair[1].id, Set(after.map(\.binding)) == Set(links.map(\.binding)) else {
                throw NSError(domain: "Native OpenCode identity switch failed readback", code: 1)
            }
            _ = try native.switchNative(pair[0], expecting: pair[1].key)
            print("PASS actual OpenCode 2.x automatic account onboarding, stable bindings, switch and restore, two synthetic accounts.")
            return
        }
        if args.count == 3 && args[2] == "setup" { try store.setup(.zsh,enabled:true); return }
        if args.count == 4 && args[2] == "native-probe", let provider = AccountProvider(rawValue: args[3]) {
            let rows = try AccountAutoSetup(home: home).observe(provider)
            precondition(rows.count == 1 && rows[0].provider == provider && rows[0].binding.count == 64)
            precondition(rows[0].snapshot.metrics.isEmpty)
            print("Verified native client login through its CLI")
            return
        }
        if args.count == 5 {
            let client = DefaultClientSwitch.Client(rawValue:args[3])!
            try store.select(client,id:UUID(uuidString:args[4]),expected:store.choice(client)); return
        }
        let local = home.appendingPathComponent(".local/bin")
        try fm.createDirectory(at:local,withIntermediateDirectories:true)
        let zsh = home.appendingPathComponent(".zshrc")
        let original = Data("# comment without newline".utf8)
        try original.write(to:zsh)
        try fm.setAttributes([.posixPermissions:0o640],ofItemAtPath:zsh.path)
        func require(_ condition: @autoclosure () throws -> Bool, _ description: String) throws {
            guard try condition() else { throw NSError(domain:description,code:2) }
        }
        func rejects(_ action:() throws -> Void) -> Bool {
            do { try action(); return false } catch { return true }
        }
        func fixture(_ name: String,_ content: String) throws -> URL {
            let dest = local.appendingPathComponent(name)
            try Data(("#!/bin/sh\nset -eu\n" + content + "\n").utf8).write(to:dest)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:dest.path)
            return dest
        }
        let one = UUID(), two = UUID()
        let folder1 = try store.ensureProfile(one), folder2 = try store.ensureProfile(two)
        let none = DefaultClientSwitch.Choice()
        var env = ["HOME":home.path,"PATH":local.path + ":/usr/bin:/bin","TMPDIR":args[1],"NO_COLOR":"1","ZDOTDIR":home.path]
        let z = URL(fileURLWithPath:"/bin/zsh")
        let q = DefaultClientSwitch.quote
        func command(_ text:String) throws -> String {
            let data = try DefaultClientSwitch.inspect(z,["-dfc", ". \"$HOME/.zshrc\"\n" + text],env:env,cwd:home)
            return String(decoding:data,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
        }
        let _ = try fixture("claude", #"""
        if [ "${1-}" = auth ]; then
          case "$CLAUDE_CONFIG_DIR" in
            *FIRST*) exit 9 ;;
          esac
          /bin/cat "$CLAUDE_CONFIG_DIR/status.fixture"
        else
          printf '%s|%s|%s\n' "${CLAUDE_CONFIG_DIR:-system}" "${ANTHROPIC_API_KEY:-unset}" "$1"
        fi
        """#)
        try Data(#"{"loggedIn":true,"authMethod":"claude.ai","email":"work@example.invalid","orgId":"work"}"#.utf8).write(to:folder1.appendingPathComponent("status.fixture"))
        try Data(#"{"loggedIn":false}"#.utf8).write(to:folder2.appendingPathComponent("status.fixture"))
        try require(store.identity(.claude,id:one).binding == "work@example.invalid|work","official identity binding")
        try require(rejects { _ = try store.identity(.claude,id:two) },"logged-out profile")
        try require(!store.hasHook(.zsh),"fresh config")
        try store.setup(.zsh,enabled:true)
        try store.setup(.zsh,enabled:true)
        try require(store.hasHook(.zsh),"one-time setup")
        try require((fm.attributesOfItem(atPath:zsh.path)[.posixPermissions] as? NSNumber)?.uint16Value == 0o640,"mode preserved")
        env["ANTHROPIC_API_KEY"] = "fixture-only"
        try require(try command("claude 'a b'") == "system|fixture-only|a b","original fallthrough")
        try store.select(.claude,id:one,expected:none)
        let chooser = [args[0],args[1],"switch","claude",two.uuidString].map(q).joined(separator:" ")
        let both = try command("claude 'a b'\n" + chooser + " || exit 1\nclaude 'c d'")
        try require(both == folder1.path + "|unset|a b\n" + folder2.path + "|unset|c d","ordinary command in same pre-existing shell")
        try require(store.choice(.claude) == .init(current:two,previous:one),"restart-safe previous account")
        let previous = try store.choice(.claude)
        var probes = 0
        try require(rejects {
            try store.select(.claude, id: one, expected: previous) {
                probes += 1
                if probes == 2 { throw AccountFailure.wrongIdentity }
            }
        }, "post-switch login race")
        try require(probes == 2 && (try store.choice(.claude)) == previous,"rollback restores selection and previous history")
        let clientSetup = AccountAutoSetup(home: home, environment: ["CLAUDE_CONFIG_DIR":folder1.path, "PATH":local.path])
        let binding = try clientSetup.observe(.claude)[0].binding
        let enrolled = AccountProfile(name:"existing", provider:.claude, source:.nativeLogin, nativeBinding:binding)
        var changed = enrolled
        changed.nativeBinding = String(repeating:"0",count:64)
        try require(rejects { try clientSetup.selectOriginal(changed,expected:previous) }, "stale original login")
        try require(try store.choice(.claude) == previous,"mismatched account leaves default unchanged")
        try clientSetup.selectOriginal(enrolled,expected:previous)
        try require(try store.choice(.claude).current == nil,"restore enrolled official account")
        try store.select(.claude,id:two,expected:store.choice(.claude))
        try require(rejects { try store.select(.claude,id:nil,expected:none) },"stale selection")
        try store.select(.claude,id:nil,expected:store.choice(.claude))
        try require(try command("claude test") == "system|fixture-only|test","original configuration restored")

        // One shell stays on A while another switches future invocations to B.
        let _ = try fixture("codex", #"""
        if [ "${1-}" = "-c" ]; then [ "$2" = 'cli_auth_credentials_store="file"' ]; shift 2; fi
        if [ "${1-}" = app-server ]; then
            IFS= read -r init
            printf '%s\n' '{"id":1,"result":{}}'
            IFS= read -r initialized
            IFS= read -r read
            printf '%s\n' '{"id":2,"result":{"account":{"type":"chatgpt","email":"team@example.invalid"}}}'
        else
            printf '%s|%s\n' "${CODEX_HOME:-system}" "$1"
        fi
        """#)
        try require(store.identity(.codex,id:one).binding == "team@example.invalid","Codex account/read")
        try store.select(.codex,id:one,expected:none)
        try require(try command("codex 'a b'") == folder1.path + "|a b","plain Codex invocation")

        let _ = try fixture("opencode", #"""
        if [ "$1 $2" = "auth list" ] && [ "${3:-}" != '--format' ]; then printf '%s\n' '└  1 credentials'; exit 0; fi
        db="$HOME/active"
        if [ "$1 $2" = "auth switch" ]; then [ "$3" = anthropic ]; printf '%s\n' "$4" > "$db"; exit 0; fi
        active=work; other=personal
        if [ -f "$db" ] && [ "$(/bin/cat "$db")" = personal ]; then active=personal; other=work; fi
        printf '[{"id":"anthropic","connections":[{"type":"env","name":"KEY"},{"type":"credential","id":"%s","label":"%s"},{"type":"credential","id":"%s","label":"%s"}]}]\n' "$active" "$active" "$other" "$other"
        """#)
        try require(store.identity(.opencode,id:one).binding == nil,"legacy OpenCode avoids claiming a known identity")
        let accounts = try store.nativeAccounts()
        try require(accounts.count == 2 && accounts[0].active && !accounts[1].active,"native active order")
        let after = try store.switchNative(accounts[1],expecting:"work")
        try require(after.first?.key == "personal","native CLI switch+readback")
        try require(rejects { _ = try store.switchNative(accounts[0],expecting:"work") },"native external conflict")
        _ = try store.switchNative(accounts[0],expecting:"personal")

        try store.setup(.zsh,enabled:false)
        try require(Data(contentsOf:zsh) == original,"byte-exact shell restoration")
        try store.setup(.bash,enabled:true)
        try store.setup(.bash,enabled:false)
        try require(!fm.fileExists(atPath:home.appendingPathComponent(".bashrc").path),"originally absent shell file")
        let profile = home.appendingPathComponent(".profile")
        try original.write(to:profile)
        try store.setup(.bashLogin,enabled:true)
        try require(store.startupFile(.bashLogin) == profile,"preserve Bash's selected login startup file")
        try store.setup(.bashLogin,enabled:false)
        try require(Data(contentsOf:profile) == original,"Bash restoration")
        let config = home.appendingPathComponent("xdg")
        let fishStore = DefaultClientSwitch(home:home, environment:["XDG_CONFIG_HOME":config.path])
        let fishConfig = fishStore.startupFile(.fish)
        try require(!fishStore.hasHook(.fish),"unused Fish does not create directories")
        try fishStore.setup(.fish,enabled:true)
        try fishStore.setup(.fish,enabled:true)
        try require(fishStore.hasHook(.fish),"Fish has an idempotent hook")
        if let fish = ProcessInfo.processInfo.environment["LUMA_TEST_FISH"] {
            var fishEnv = env
            fishEnv["XDG_CONFIG_HOME"] = config.path
            fishEnv["TERM"] = "dumb"
            let output = try DefaultClientSwitch.inspect(URL(fileURLWithPath:fish), ["-ic", "codex 'fish arg'"], env:fishEnv,cwd:home)
            try require(String(decoding:output,as:UTF8.self).contains(folder1.path + "|fish arg"),"real Fish uses the selected profile")
        }
        let direct = try store.automationExecutable(.codex)
        let output = try DefaultClientSwitch.inspect(direct, ["automation arg"], env:env,cwd:home)
        try require(String(decoding:output,as:UTF8.self).contains(folder1.path + "|automation arg"),"noninteractive invocation skips shell setup")
        try fishStore.setup(.fish,enabled:false)
        try require(!fm.fileExists(atPath:fishConfig.path),"remove initially missing Fish config")
        try original.write(to:fishConfig)
        try fishStore.setup(.fish,enabled:true)
        try fishStore.setup(.fish,enabled:false)
        try require(Data(contentsOf:fishConfig) == original,"Fish preserves user configuration")
        let link = home.appendingPathComponent("linked")
        try fm.createSymbolicLink(at:link,withDestinationURL:config)
        let linked = DefaultClientSwitch(home:home,environment:["XDG_CONFIG_HOME":link.path])
        try require(rejects { try linked.setup(.fish,enabled:true) },"Fish rejects a symlink config ancestor")
        try require(Data(contentsOf:fishConfig) == original,"linked Fish target untouched")
        let outside = DefaultClientSwitch(home:home,environment:["XDG_CONFIG_HOME":"/private/tmp"])
        try require(rejects { try outside.setup(.fish,enabled:true) },"Fish rejects out-of-home edit")
        try fm.removeItem(at:zsh); try fm.createSymbolicLink(at:zsh,withDestinationURL:profile)
        try require(rejects { try store.setup(.zsh,enabled:true) },"symlink rejection")
        try require(Data(contentsOf:profile) == original,"symlink target untouched")
        print("PASS default CLI setup, ordinary commands in same shell, verified identity, login rejection, untouched original account, exact rollback, existing and missing rc files, mode, quoting, stale switches and native OpenCode readback")
    }
}
