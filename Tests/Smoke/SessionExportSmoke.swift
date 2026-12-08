import Foundation
import SQLite3

@main struct SessionExportSmoke {
    static func checkLocalModelResume(row: OpenCodeSession, home: URL, binary: URL) throws {
        let profile = LocalOpenCodeProfile(endpoint: "http://127.0.0.1:11434", model: "fixture:small", major: 1)
        try profile.save(home: home)
        try profile.save(home: home)
        let folder = profile.directory(home).appendingPathComponent("data")
        let dbPath = folder.appendingPathComponent("opencode/opencode.db").path
        let indexed = HistoryFiles.locations(home, [:], profiles: []).databases.map { historyPOSIXPath($0.path) }
        guard indexed.contains(historyPOSIXPath(dbPath)) else { fatalError("Local profile not indexed: \(indexed) expected \(dbPath)") }
        let stub = """
        #!/bin/sh
        if [ "$1" = --version ]; then echo '1.19.6'; exit 0; fi
        /usr/bin/printf '%s\\n' "$XDG_DATA_HOME" "$OPENCODE_CONFIG_CONTENT" "$OPENAI_API_KEY" "$@"
        """
        try Data(stub.utf8).write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let script = try SessionResumeScript.create(target: .openCode(row), directory: nil, temporary: home, home: home,
                                                    historyFolder: folder)
        let proc = Process(), pipe = Pipe()
        proc.executableURL = script; proc.currentDirectoryURL = home
        proc.environment = ["HOME":home.path, "ZDOTDIR":home.path, "PATH":"/usr/bin:/bin", "OPENAI_API_KEY":"foreign-fixture"]
        proc.standardInput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice; proc.standardOutput = pipe
        try proc.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        proc.waitUntilExit()
        guard proc.terminationStatus == 0 && !out.contains("foreign-fixture") && out.contains(folder.path) &&
                out.contains("127.0.0.1:11434/v1") && out.hasSuffix("--model\nluma-ollama/fixture:small\n--session\n" + row.id + "\n") else {
            fatalError("Local resume output: \(proc.terminationStatus) / \(out)")
        }
        let receipt = profile.directory(home).appendingPathComponent("model.json")
        try Data(#"{"endpoint":"https://elsewhere.invalid","model":"wrong","major":1}"#.utf8).write(to: receipt)
        precondition(!HistoryFiles.locations(home, [:], profiles: []).databases.contains { historyPOSIXPath($0.path) == historyPOSIXPath(dbPath) })
        do {
            _ = try SessionResumeScript.create(target: .openCode(row), directory: nil, temporary: home, home: home, historyFolder: folder)
            preconditionFailure("accepted modified local session receipt")
        } catch DefaultClientFailure.changed {}
    }

    @MainActor static func main() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let fm = FileManager.default, now = Date()
        let date = ISO8601DateFormatter().string(from: now)
        let tunnel = GatewayPeerTunnel(host: "sample.local", user: "alice", apiPort: 8766, sshPort: 22)!
        precondition(GatewayPeerTunnel(host: "-X", user: "alice", apiPort: 8766, sshPort: 22) == nil)
        precondition(GatewayPeerTunnel(host: "sample.local", user: "a b", apiPort: 8766, sshPort: 22) == nil)
        let ssh = Process(), output = Pipe()
        ssh.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        ssh.arguments = ["-G"] + tunnel.arguments
        ssh.standardOutput = output
        ssh.standardError = FileHandle.nullDevice
        try ssh.run()
        let config = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        ssh.waitUntilExit()
        precondition(ssh.terminationStatus == 0 && config.contains("stricthostkeychecking true") &&
                     config.contains("localforward [127.0.0.1]:8766 [127.0.0.1]:8766") && config.contains("user alice"))
        let uuid = UUID()
        func local(_ source: LocalSession.Source, id: UUID, body: String, stamp: Date) throws -> LocalSession {
            let base = source == .codex ? ".codex/sessions" : ".claude/projects/sample"
            let dir = root.appendingPathComponent(base)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let file = dir.appendingPathComponent((source == .codex ? "rollout-" : "") + id.uuidString + ".jsonl")
            try Data(body.utf8).write(to:file)
            try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path)
            return .init(source:source,uuid:id,path:file,modified:stamp,archived:false)
        }
        let body = (0..<40).map { #"{"type":"response_item","payload":{"type":"message","role":"assistant","content":[{"type":"output_text","text":"mark-\#($0)"}]}}"# }
            .joined(separator:"\n") + "\n" + String(repeating:"x",count:1_048_600) + "\n" +
            #"{"type":"event_msg","timestamp":"\#(date)","payload":{"type":"turn_started"}}"#
        let codex = try local(.codex,id:uuid,body:body,stamp:now)
        let project = root.appendingPathComponent("a'b $HOME (demo)")
        try fm.createDirectory(at:project,withIntermediateDirectories:true)
        let bin = root.appendingPathComponent(".local/bin")
        try fm.createDirectory(at:bin,withIntermediateDirectories:true)
        let fixture = bin.appendingPathComponent("codex")
        try Data("#!/bin/sh\nprintf '%s\\n' \"$PWD\" \"$CODEX_HOME\" \"$@\"".utf8).write(to:fixture)
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:fixture.path)
        let wrappers = root.appendingPathComponent("Library/Application Support/Luma/ClientDefaults/bin")
        try fm.createDirectory(at:wrappers, withIntermediateDirectories:true)
        try fm.createSymbolicLink(at:wrappers.appendingPathComponent("codex"),withDestinationURL:URL(fileURLWithPath:"/usr/bin/false"))
        try Data(("export PATH=" + SessionTerminal.shellQuoted(wrappers.path + ":" + bin.path) + ":\"$PATH\"\n").utf8)
            .write(to:root.appendingPathComponent(".zshrc"))
        let script = try SessionResumeScript.create(target:.local(codex), directory:project, temporary:root, home:root,environment:[:])
        precondition(fm.isExecutableFile(atPath:script.path))
        let permissions = try fm.attributesOfItem(atPath:script.path)[.posixPermissions] as? NSNumber
        precondition(permissions?.intValue == 0o700)
        precondition(SessionTerminalChoice.allCases.count == 8)
        precondition(Set(SessionTerminalChoice.allCases.map(\.bundleID)).count == 8)
        for terminal in SessionTerminalChoice.allCases {
            let args = terminal.applicationArguments(script:script)
            switch terminal {
            case .terminal,.iTerm,.ghostty,.warp: precondition(args == nil)
            case .wezterm,.kaku: precondition(args == ["start","--","/bin/sh",script.path])
            case .kitty: precondition(args == ["-o","macos_quit_when_last_window_closed=yes","/bin/sh",script.path])
            case .alacritty: precondition(args == ["-e","/bin/sh",script.path])
            }
        }
        let proc = Process(), lines = Pipe()
        proc.executableURL = script
        proc.environment = ["HOME":root.path, "ZDOTDIR":root.path, "PATH":"/usr/bin:/bin", "TERM":"dumb"]
        proc.currentDirectoryURL = root
        proc.standardInput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice; proc.standardOutput = lines
        try proc.run()
        let transcript = String(decoding:lines.fileHandleForReading.readDataToEndOfFile(),as:UTF8.self)
        proc.waitUntilExit()
        precondition(proc.terminationStatus == 0 && transcript.hasSuffix([project.path,root.appendingPathComponent(".codex").path,"resume",uuid.uuidString.lowercased(),""].joined(separator:"\n")))
        precondition(!fm.fileExists(atPath:script.path))
        let bad = OpenCodeSession(id:"ses_; false",title:"",directory:project.path,modified:now,archived:false)
        do { _ = try SessionResumeScript.create(target:.openCode(bad),directory:nil,temporary:root); preconditionFailure() } catch {}
        let claude = try local(.claude,id:UUID(),body:#"{"type":"assistant","cwd":"\#(root.path)","message":{"role":"assistant","stop_reason":"end_turn","content":"Claude result"}}"#,stamp:now)
        for d in 1...3 { _ = try local(.claude,id:UUID(),body:"",stamp:now.addingTimeInterval(Double(d) * -100)) }
        let dbfile = OpenCodeDatabase.url(home:root,environment:[:])
        try fm.createDirectory(at:dbfile.deletingLastPathComponent(),withIntermediateDirectories:true)
        var handle: OpaquePointer?
        precondition(sqlite3_open(dbfile.path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        func sql(_ s:String) { precondition(sqlite3_exec(handle,s,nil,nil,nil) == SQLITE_OK, String(cString:sqlite3_errmsg(handle))) }
        sql("CREATE TABLE session(id TEXT PRIMARY KEY,title TEXT,directory TEXT,time_updated INTEGER,time_archived INTEGER)")
        sql("CREATE TABLE message(id TEXT PRIMARY KEY,session_id TEXT,time_created INTEGER,data TEXT)")
        sql("CREATE TABLE part(id TEXT PRIMARY KEY,session_id TEXT,message_id TEXT,time_created INTEGER,data TEXT)")
        sql("INSERT INTO session VALUES('ses_test','测试','/tmp',\(Int(now.timeIntervalSince1970*1000)),NULL)")
        sql("INSERT INTO message VALUES('m','ses_test',1,'{\"role\":\"user\"}')")
        for i in 0..<35 { sql("INSERT INTO part VALUES('p\(i)','ses_test','m',\(i),'{\"type\":\"text\",\"text\":\"open-\(i)\"}')") }
        sql("INSERT INTO part VALUES('broken','ses_test','m',200,'not-json')")
        let oc = try OpenCodeSessions.scan(home:root,environment:[:]).rows[0]
        try checkLocalModelResume(row: oc, home: root, binary: bin.appendingPathComponent("opencode"))
        let recent = SessionTarget.recent(home:root,environment:[:])
        precondition(recent.rows.count == 4 && !recent.partial && recent.rows.contains { $0.id == SessionTarget.openCode(oc).id })
        let known = try SessionLibrary.recordedDirectory(claude, home:root)
        let unknown = try SessionLibrary.recordedDirectory(codex, home:root)
        precondition(known == root.path && unknown == nil)
        let groups = SessionGroup.group([SessionTarget.local(codex), .local(claude)], project: { $0.id == claude.id ? root.path : "" }, grouped: true)
        precondition(groups.map(\.project) == ["", root.path])
        let allHits = try SessionFind.search([.local(codex)], needle: .init(text: "MaRK-39", sensitive: false),
                                             scope: .conversation, home: root, environment: [:])
        let jump = allHits.hits[SessionTarget.local(codex).id]!
        precondition(jump.page > 0 && jump.snippet.contains("mark-39"))
        let replay = try SessionLibrary.page(codex, from: jump.localCursors[jump.page], home: root)
        precondition(replay.messages[jump.message].contains("mark-39"))
        let sensitive = try SessionFind.search([.local(codex)], needle: .init(text: "MaRK-39", sensitive: true),
                                               scope: .conversation, home: root, environment: [:])
        precondition(sensitive.hits.isEmpty)
        let openHits = try SessionFind.search([.openCode(oc)], needle: .init(text: "open-34", sensitive: true),
                                              scope: .conversation, home: root, environment: [:])
        let ocJump = openHits.hits[SessionTarget.openCode(oc).id]!
        let ocPage = try OpenCodeSessions.page(id: oc.id, number: ocJump.page, home: root, environment: [:])
        precondition(ocJump.page == 2 && ocPage.messages[ocJump.message].contains("open-34"))
        let chinese = SessionNeedle(text: "中文", sensitive: true)
        let word = "消息，中文内容"
        precondition(chinese.snippet(word, chinese.range(in: word)!) == word && String(chinese.highlighted(word).characters) == word)
        let outfile = root.appendingPathComponent("out.md")
        for (target, count, skipped, marker) in [(SessionTarget.local(codex),40,1,"mark-39"),(.local(claude),1,0,"Claude result"),(.openCode(oc),35,1,"open-34")] {
            let result = try SessionMarkdown.save(target,to:outfile,home:root,environment:[:])
            let text = try String(contentsOf:outfile,encoding:.utf8)
            precondition(result.messages == count && result.omitted == skipped && !result.limited && text.contains(marker))
            precondition(text.contains("部分导出") == (skipped > 0))
        }
        let limited = try SessionMarkdown.save(.local(codex),to:outfile,home:root,environment:[:],outputLimit:100)
        precondition(limited.limited && limited.messages < 40)
        let original = try Data(contentsOf:outfile)
        let work = Task {
            try SessionMarkdown.save(.local(codex),to:outfile,home:root) { count in
                if count >= 32 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do { _ = try await work.value; preconditionFailure() } catch is CancellationError {}
        let check = try Data(contentsOf:outfile)
        precondition(check == original)
        let active = try SessionTarget.local(codex).activity(home:root)
        let ended = try SessionTarget.local(claude).activity(home:root)
        precondition(active == "运行中" && SessionTarget.shouldConfirm(active) && !SessionTarget.shouldConfirm(ended) && SessionTarget.shouldConfirm("未知"))
        let suite = "luma.pins.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let pins = SessionPins(defaults:defaults)
        pins.toggle(codex.id)
        precondition(SessionPins(defaults:defaults).ids.contains(codex.id))
        pins.toggle(codex.id)
        precondition(SessionPins(defaults:defaults).ids.isEmpty)
        print("PASS three-client Markdown export, pagination, omissions, atomic preservation, menu recents, persistent pins and active/unknown resume confirmation.")
    }
}
