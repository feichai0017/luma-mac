import Foundation

extension AccountSmoke {
    @MainActor static func nativeAccounts() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("luma-local-account-" + UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: home) }
        let bin = home.appendingPathComponent(".local/bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let suite = "org.luma.account-setup." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let book = AccountBook(defaults: defaults)
        let legacy = AccountProfile(name: "Original", provider: .claude, source: .manual)
        try book.save(legacy, credential:"")
        let backend = AccountAutoSetup(home: home, environment: ["CLAUDE_CODE_OAUTH_TOKEN":"must-not-leak","OPENAI_API_KEY":"must-not-leak"])
        func tool(_ name: String, body: String) throws {
            let file = bin.appendingPathComponent(name)
            try Data(body.utf8).write(to: file)
            try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:file.path)
        }
        try tool("claude",body: """
        #!/bin/sh
        test -z "$CLAUDE_CODE_OAUTH_TOKEN" && test -z "$OPENAI_API_KEY" || exit 9
        test "$1 $2 $3" = 'auth status --json' || exit 7
        echo '{"loggedIn":true,"email":"test@example.invalid","orgId":"123","authMethod":"claude.ai","accessToken":"SECRET-VALUE"}'
        """)
        try tool("opencode",body: """
        #!/bin/sh
        case "$3" in
          --format) echo '[{"id":"acme","connections":[{"type":"credential","id":"opaque1","label":"Work"},{"type":"credential","id":"opaque2","label":"Private"}]}]' ;;
          *) exit 1 ;;
        esac
        """)
        try tool("codex",body: """
        #!/usr/bin/python3
        import json,sys
        assert "-c" not in sys.argv and "app-server" in sys.argv
        for line in sys.stdin:
            msg=json.loads(line)
            if "id" not in msg: continue
            body = {"account":{"type":"chatgpt","email":"test@example.invalid"}} if msg["method"]=="account/read" else {"rateLimits":{"primary":{"usedPercent":32}}}
            print(json.dumps({"id":msg["id"],"result":body}),flush=True)
        """)
        let codex = try backend.observe(.codex)
        precondition(codex.first?.snapshot.metrics.first?.value == 32)
        let claude = try backend.observe(.claude), openCode = try backend.observe(.opencode)
        precondition(claude.count == 1 && openCode.count == 2)
        let all = codex + claude + openCode
        let linked = try book.linkNative(all)
        let linkedAgain = try book.linkNative(all)
        precondition(linked == linkedAgain && Set(linked).count == 4 && book.state.profiles.count == 5)
        precondition(book.active?.id == legacy.id)
        let stored = String(decoding:defaults.data(forKey:AccountBook.storageKey)!,as:UTF8.self)
        precondition(!stored.contains("SECRET-VALUE") && !stored.contains("opaque1") && !stored.contains("opaque2") && !stored.contains("must-not-leak"))
        let backgroundCodex = try backend.observeForDiscovery(.codex)
        precondition(backgroundCodex.count == 1 && backgroundCodex[0].snapshot.metrics.isEmpty)
        let backgroundIDs = try book.linkNative(backgroundCodex, background: true)
        precondition(backgroundIDs == [linked[0]] && book.state.profiles.first(where: { $0.id == linked[0] })?.snapshot == codex[0].snapshot)
        let originalState = book.state
        _ = try book.linkNative(try backend.observeForDiscovery(.claude), background: true)
        precondition(book.state == originalState && openCode.map(\.active) == [true, false])

        let selected = AccountProfile(name: "Selected terminal profile", provider: .claude, source: .claudeStatus)
        try book.save(selected, credential: "")
        let switches = DefaultClientSwitch(home: home, environment: [:])
        try switches.select(.claude, id: selected.id, expected: .init())
        try tool("claude", body: """
        #!/bin/sh
        test "$CLAUDE_CONFIG_DIR" = "\(switches.profile(selected.id).path)" || exit 2
        echo '{"loggedIn":true,"email":"selected@example.invalid","authMethod":"claude.ai"}'
        """)
        let managed = try backend.observeForDiscovery(.claude)
        let managedIDs = try book.linkNative(managed, background: true)
        precondition(managed.count == 1 && managed.first?.managedProfileID == selected.id && managedIDs == [selected.id])
        precondition(book.state.profiles.count == 6 && book.active?.id == selected.id)
        try switches.select(.claude, id: nil, expected: switches.choice(.claude))
        try book.delete(selected.id)
        try book.activate(legacy.id)
        try tool("claude", body: "#!/bin/sh\necho '{\"loggedIn\":true,\"email\":\"test@example.invalid\",\"orgId\":\"123\"}'\n")
        let differentContext = AccountAutoSetup(home:home, environment:["CLAUDE_CONFIG_DIR":home.appendingPathComponent("alternate").path])
        let second = try differentContext.observe(.claude)
        precondition(second[0].binding != claude[0].binding)
        let login = try backend.loginCommand(.claude)
        precondition(!login.contains("must-not-leak") && login.contains("'auth' 'login'"))
        try tool("opencode",body:"#!/bin/sh\nif [ -n \"$3\" ]; then exit 1; fi\necho '1 credentials'\n")
        let fallback = try backend.observe(.opencode)
        precondition(fallback.count == 1 && fallback[0].snapshot.metrics.isEmpty && fallback[0].title.contains("本机"))
        try tool("opencode",body:"#!/bin/sh\necho '0 credentials'\n")
        do { _ = try backend.observe(.opencode); preconditionFailure("Reported zero logins as linked") } catch AccountAutoSetup.Issue.signedOut {}
        try tool("opencode", body: """
        #!/bin/sh
        case "$1:$3" in
            --version:) echo 'opencode 2.4.5' ;;
            auth:--format) exit 1 ;;
            *) echo '1 credentials' ;;
        esac
        """)
        do { _ = try backend.observe(.opencode); preconditionFailure("Used shared background server after a 2.x failure") }
        catch AccountAutoSetup.Issue.unsupported {}
        try tool("claude",body:"#!/bin/sh\necho '{\"loggedIn\":false}'; exit 1\n")
        do { _ = try backend.observe(.claude); preconditionFailure("Reported signed-out as linked") } catch AccountAutoSetup.Issue.signedOut {}
        // Both clients can come from Bun or a custom PATH. A wrapper or
        // directory named after a CLI must never hide the next executable.
        let switcher = DefaultClientSwitch(home: home, environment: [:])
        let wrapper = try switcher.automationExecutable(.claude)
        let bun = home.appendingPathComponent(".bun/bin", isDirectory: true)
        let packages = home.appendingPathComponent("packages/bin", isDirectory: true)
        let shims = home.appendingPathComponent("shims", isDirectory: true)
        for folder in [bun, packages, shims] { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
        let claudeFile = bin.appendingPathComponent("claude")
        try fm.removeItem(at: claudeFile)
        try fm.createSymbolicLink(at: claudeFile, withDestinationURL: wrapper)
        try fm.linkItem(at: wrapper, to: shims.appendingPathComponent("claude"))
        try fm.createDirectory(at: bun.appendingPathComponent("claude"), withIntermediateDirectories: true)
        let real = packages.appendingPathComponent("claude")
        try Data("#!/bin/sh\ncommand -v runtime-helper >/dev/null || exit 8\necho '{\"loggedIn\":true,\"email\":\"path@example.invalid\"}'\n".utf8).write(to: real)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: real.path)
        let runtime = home.appendingPathComponent("runtime", isDirectory: true)
        try fm.createDirectory(at: runtime, withIntermediateDirectories: true)
        let helper = runtime.appendingPathComponent("runtime-helper")
        try Data("#!/bin/sh\n".utf8).write(to: helper)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
        let discovery = AccountAutoSetup(home: home, environment: ["PATH": [switcher.bin.path, "relative", shims.path, packages.path, runtime.path].joined(separator: ":")])
        let fromPath = try discovery.executable(.claude)
        precondition(fromPath.path == real.path)
        let fromPathReadings = try discovery.observe(.claude)
        precondition(fromPathReadings.first?.title.contains("path@example.invalid") == true)
        try fm.removeItem(at: bun.appendingPathComponent("claude"))
        try fm.createSymbolicLink(at: bun.appendingPathComponent("claude"), withDestinationURL: real)
        let fromBun = try backend.executable(.claude)
        guard fromBun.path.hasSuffix("/.bun/bin/claude") else { throw NSError(domain: "Bun discovery selected " + fromBun.path + " over " + real.path, code: 1) }
        print("PASS Bun and custom PATH, executable regular files, wrapper symlink and hardlink exclusion, runtime lookup.")
        try book.delete(linked[0]); precondition(book.active?.id == legacy.id)
        let restored = AccountBook(defaults: defaults)
        let suppressed = try restored.linkNative(backgroundCodex, background: true)
        precondition(suppressed.isEmpty && restored.state.profiles.allSatisfy { $0.nativeBinding != codex[0].binding })
        let reconnected = try restored.linkNative(codex)
        let detectedAgain = try restored.linkNative(backgroundCodex, background: true)
        precondition(reconnected.count == 1 && detectedAgain == reconnected)
        print("PASS native account discovery: three CLIs, structured and legacy OpenCode, Codex quota, context binding, no secret copy, no duplicate profiles, preserved active account.")
    }
}
