import CryptoKit
import Darwin
import Foundation
import SQLite3

@main struct AgentCatalogSessionsSmoke {
    static func main() throws {
        let fm = FileManager.default
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let root = home.appending(path: "workspace", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        func write(_ relative: String, _ bytes: Data) throws -> URL {
            let path = home.appending(path: relative)
            try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try bytes.write(to: path)
            return path
        }
        func json(_ value: Any) throws -> String {
            String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
        }
        let skill = try write("local/fixture-skill/SKILL.md", Data("---\nname: fixture-skill\ndescription: Test\n---\nlocal instructions".utf8)).deletingLastPathComponent()
        let endpoint = "https://example.org/mcp"
        let codexAvailable = ["/Applications/Codex.app/Contents/Resources/codex", "/opt/homebrew/bin/codex", "/usr/local/bin/codex"].contains { fm.isExecutableFile(atPath: $0) }
        let sentinel = home.appending(path: "unreviewed-command-ran")
        let inert = "[mcp_servers.unrelated]\ncommand = \"/usr/bin/touch\"\nargs = [" + AgentClientConfig.quoted(sentinel.path) + "]\n"
        _ = try write("workspace/.codex/config.toml", Data(inert.utf8))
        for client in ConnectClient.allCases {
            if client != .codex || codexAvailable {
                for remove in [false, true] {
                    let change = try AgentToolCatalog.prepare(root: root, client: client, name: "fixture-mcp", endpoint: endpoint, skill: nil, remove: remove)
                    try AgentToolCatalog.apply(change)
                    let entries = try AgentToolCatalog.entries(root: root, client: client, skills: false)
                    precondition(entries.count == (remove ? 0 : 1))
                    if !remove {
                        let duplicate = try? AgentToolCatalog.prepare(root: root, client: client, name: "fixture-mcp", endpoint: endpoint, skill: nil, remove: false)
                        precondition(duplicate == nil)
                    }
                }
            }
            for remove in [false,true] {
                let change = try AgentToolCatalog.prepare(root: root, client: client, name: "fixture-skill", endpoint: "", skill: skill, remove: remove)
                try AgentToolCatalog.apply(change)
                let links = try AgentToolCatalog.entries(root: root, client: client, skills: true)
                precondition(links.count == (remove ? 0 : 1) && fm.fileExists(atPath: skill.appending(path: "SKILL.md").path))
            }
        }
        precondition(!fm.fileExists(atPath: sentinel.path))
        let content = Data("---\nname: fixture-skill\ndescription: Remote fixture\n---\nInstructions".utf8)
        let sha = Insecure.SHA1.hash(data: Data(("blob " + String(content.count) + "\0").utf8) + content).map { String(format: "%02x", $0) }.joined()
        let tree = try json(["truncated": false, "sha": String(repeating:"a",count:40), "tree": [
            ["path":"skills/fixture-skill/SKILL.md","mode":"100644","type":"blob","size":content.count,"sha":sha],
            ["path":"skills/excluded/SKILL.md","mode":"120000","type":"blob","size":content.count,"sha":sha]]])
        let official = try AgentRemoteSkills.parse(tree: Data(tree.utf8))
        precondition(official.count == 1)
        let package = AgentRemoteSkills.Download(skill: official[0],content:["SKILL.md":content])
        let library = home.appending(path:"library")
        let reviewed = try AgentToolCatalog.remoteChange(root: root,client:.claude,source:AgentRemoteSkills.cached(official[0],library:library),payload:content)
        let installed = try AgentRemoteSkills.save(package,library:library)
        _ = try AgentRemoteSkills.save(package,library:library)
        try AgentToolCatalog.apply(reviewed)
        let revoke = try AgentToolCatalog.prepare(root:root,client:.claude,name:"fixture-skill",endpoint:"",skill:installed,remove:true)
        try AgentToolCatalog.apply(revoke)
        try Data("forged".utf8).write(to:installed.appending(path:"SKILL.md"))
        if (try? AgentRemoteSkills.save(package,library:library)) != nil { fatalError("reused modified package") }
        let communityRows = try json(["skills":[["id":"vercel-labs/examples/fixture-skill","name":"fixture-skill","source":"vercel-labs/examples"],
            ["id":"mintlify.com/example","name":"Example","source":"mintlify.com"]]])
        let hits = try AgentRemoteSkills.searchHits(Data(communityRows.utf8))
        precondition(hits.count == 2 && hits[0].github && !hits[1].github && hits[1].page?.host == "skills.sh")
        let blob: [String:Any] = ["path":"packages/curated/fixture-skill/SKILL.md","mode":"100644","type":"blob","size":content.count,"sha":sha]
        let commit = String(repeating:"b",count:40)
        let manifest = try json(["truncated":false,"tree":[blob]])
        let resolved = try AgentRemoteSkills.communitySkill(tree:Data(manifest.utf8),commit:commit,hit:hits[0])
        precondition(resolved.repository == hits[0].source && resolved.revision == commit && resolved.folder == "packages/curated/fixture-skill")
        var second = blob; second["path"] = "alternate/fixture-skill/SKILL.md"
        let duplicated = try json(["truncated":false,"tree":[blob,second]])
        if (try? AgentRemoteSkills.communitySkill(tree:Data(duplicated.utf8),commit:commit,hit:hits[0])) != nil { fatalError("ambiguous skill root") }
        precondition(AgentRemoteSkills.declaredName(String(decoding:content,as:UTF8.self)) == "fixture-skill")
        let stale = try AgentToolCatalog.prepare(root: root, client: .claude, name: "other", endpoint: endpoint, skill: nil, remove: false)
        let unrelated = Data(#"{"mcpServers":{"prior":{"command":"/local"}}}"#.utf8)
        try unrelated.write(to: root.appending(path: ".mcp.json"))
        if (try? AgentToolCatalog.apply(stale)) != nil { fatalError("stale config accepted") }
        let kept = try Data(contentsOf: root.appending(path: ".mcp.json"))
        precondition(kept == unrelated)
        let file = try write("workspace/out/image.iso", Data(repeating: 0x41, count: 65536))
        try fm.linkItem(at: file, to: root.appending(path:"out/linked.iso"))
        try fm.createSymbolicLink(at: root.appending(path:"out/escape"), withDestinationURL: home)
        var info = stat(); precondition(stat(file.path, &info) == 0)
        let at = ISO8601DateFormatter().string(from: Date())
        let codexID = UUID(), claudeID = UUID(), outsideID = UUID()
        let cPath = ".codex/sessions/rollout-" + codexID.uuidString + ".jsonl"
        let aPath = ".claude/projects/demo/" + claudeID.uuidString + ".jsonl"
        let outside = home.appending(path: "workspace-extra")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        _ = try write(".claude/projects/demo/" + outsideID.uuidString + ".jsonl", Data(try json(["cwd":outside.path]).utf8))
        let codexEvents: [[String: Any]] = [
            ["type":"session_meta","payload":["cwd": root.path]],
            ["timestamp":at, "type":"event_msg", "payload":["type":"task_started"]],
            ["timestamp":at,"type":"response_item","payload":["type":"function_call","name":"read_file","arguments":try json(["path":"out/image.iso"])]],
            ["timestamp":at,"type":"event_msg","payload":["type":"exec_command_end","exit_code":2,"stderr":"fixture denied"]],
            ["timestamp":at,"type":"response_item","payload":["type":"function_call","name":"request_user_input","arguments":"{}"]]
        ]
        let claudeEvents: [[String: Any]] = [
            ["cwd":root.path,"message":["role":"assistant","content":[["type":"tool_use","name":"Read","input":["file_path":file.path]]]]],
            ["timestamp":at,"message":["role":"user","content":[["type":"tool_result","is_error":true,"content":"fixture failed"]]]],
            ["timestamp":at,"message":["role":"assistant","content":[],"stop_reason":"end_turn"]]
        ]
        _ = try write(cPath, Data(try codexEvents.map(json).joined(separator:"\n").utf8))
        _ = try write(aPath, Data(try claudeEvents.map(json).joined(separator:"\n").utf8))
        let index = SessionLibrary.scan(home:home)
        let c = index.rows.first { $0.uuid == codexID }!, a = index.rows.first { $0.uuid == claudeID }!
        let cErr = try SessionLibrary.page(c,from:.init(),home:home,scope:.errors).messages
        let cArgs = try SessionLibrary.page(c,from:.init(),home:home,scope:.arguments).messages
        let cState = try SessionLibrary.activity(c,home:home), staleState = try SessionLibrary.activity(c,home:home,now:Date().addingTimeInterval(900))
        let aState = try SessionLibrary.activity(a,home:home), aErrors = try SessionLibrary.page(a,from:.init(),home:home,scope:.errors).messages
        precondition(cArgs.count == 2 && cErr.count == 1 && cErr[0].contains("denied") && cState == "等待输入" && staleState.hasPrefix("未知"))
        precondition(aState == "已结束" && aErrors == ["fixture failed"])
        let path = OpenCodeDatabase.url(home:home,environment:[:])
        try fm.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        precondition(sqlite3_open(path.path,&db) == SQLITE_OK)
        func sql(_ command: String) { precondition(sqlite3_exec(db,command,nil,nil,nil) == SQLITE_OK) }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        sql("CREATE TABLE session(id TEXT,title TEXT,directory TEXT,time_updated INTEGER,time_archived INTEGER)")
        sql("CREATE TABLE message(id TEXT,session_id TEXT,time_created INTEGER,data TEXT)")
        sql("CREATE TABLE part(id TEXT,message_id TEXT,session_id TEXT,time_created INTEGER,data TEXT)")
        sql("INSERT INTO session VALUES('ses_abc','fixture','\(root.path.replacingOccurrences(of:"'",with:"''"))',\(now),NULL)")
        sql(#"INSERT INTO message VALUES('m','ses_abc',\#(now),'{"role":"assistant","error":{"message":"fixture network error"}}')"#)
        sql(#"INSERT INTO part VALUES('p','m','ses_abc',\#(now+1),'{"type":"tool","tool":"read","state":{"input":{"filePath":"out/linked.iso"},"status":"error","error":"fixture file error"}}')"#)
        sql(#"INSERT INTO part VALUES('q','m','ses_abc',\#(now+2),'{"type":"tool","tool":"question","state":{"input":{},"status":"pending"}}')"#)
        sqlite3_close(db)
        let oe = try OpenCodeSessions.page(id:"ses_abc",number:0,home:home,environment:[:],field:.errors)
        let oa = try OpenCodeSessions.page(id:"ses_abc",number:0,home:home,environment:[:],field:.arguments)
        let os = try OpenCodeSessions.activity(id:"ses_abc",home:home,environment:[:],now:Date().addingTimeInterval(1))
        precondition(os == "等待输入" && oe.messages.count == 2 && oa.messages.count == 2)
        let report = try ProjectSessionFootprint.inspect(root:root,locations:["out","out/linked.iso"],home:home,environment:[:])
        precondition(report.files == 1 && report.allocated == Int64(info.st_blocks) * 512 && report.referencedBytes == report.allocated)
        precondition(report.rows.count == 3 && report.rows.allSatisfy { $0.referenced.count == 1 } && report.transcriptBytes > 0)
        _ = try write("workspace/.codex/config.toml", Data("[mcp_servers.used]\nurl = \"https://example.org\"\n[mcp_servers.quiet]\nurl = \"https://example.org\"\n".utf8))
        _ = try write("workspace/.mcp.json", Data(try json(["mcpServers":["quiet":["command":"noop"]]]).utf8))
        _ = try write("workspace/opencode.json", Data(try json(["mcp":["used":["type":"remote"],"quiet":["type":"remote"]]]).utf8))
        for folder in ["workspace/.agents/skills/idle","workspace/.claude/skills/seen","workspace/.opencode/skills/known"] {
            _ = try write(folder + "/SKILL.md", content)
        }
        let cCall: [String:Any] = ["type":"response_item","timestamp":at,"payload":["type":"function_call","call_id":"c1","namespace":"mcp__used","name":"lookup"]]
        let aCall: [String:Any] = ["type":"assistant","timestamp":at,"message":["role":"assistant","content":[["type":"tool_use","id":"a1","name":"Skill","input":["skill":"seen"]]]]]
        _ = try write(cPath, Data(try (codexEvents + [cCall]).map(json).joined(separator:"\n").utf8))
        _ = try write(aPath, Data(try (claudeEvents + [aCall]).map(json).joined(separator:"\n").utf8))
        precondition(sqlite3_open(path.path,&db) == SQLITE_OK)
        sql(#"INSERT INTO part VALUES('t','m','ses_abc',\#(now),'{"type":"tool","tool":"used_lookup","callID":"t"}')"#)
        sql(#"INSERT INTO part VALUES('s','m','ses_abc',\#(now),'{"type":"tool","tool":"skill","callID":"s","state":{"input":{"name":"known"}}}')"#)
        sqlite3_close(db)
        let usage = try CallActivity.report(home:home,now:Date().addingTimeInterval(5),project:root)
        func measured(_ client:String,_ kind:String,_ name:String) -> Int? {
            guard let row = usage.installed.first(where:{ $0.source == client && $0.kind == kind && $0.name == name }) else { fatalError("missing registration " + name) }
            return row.observed
        }
        precondition(measured("Codex","MCP","used") == 1 && measured("Codex","MCP","quiet") == 0 && measured("Codex","Skill","idle") == nil)
        precondition(measured("Claude Code","MCP","quiet") == 0 && measured("Claude Code","Skill","seen") == 1)
        precondition(measured("OpenCode","MCP","used") == 1 && measured("OpenCode","Skill","known") == 1 && measured("OpenCode","Skill","idle") == 0)
        precondition(usage.clientCoverage.count == 3 && usage.clientCoverage.allSatisfy { $0.events > 0 })
        for days in [7, 30, 90, 0] {
            let result = try CallActivity.report(home: home, now: Date().addingTimeInterval(5), project: root, days: days, source: "OpenCode")
            precondition(result.days == days && result.ranking.allSatisfy { $0.source == "OpenCode" })
            if days != 0 { precondition(result.daily.count == days) }
        }
        print("PASS MCP register/revoke, local/official Skills, Skills.sh source identity and ambiguity checks, three-client observed/zero/unknown coverage, structured search, activity, project boundary and inode deduplication. Codex CLI validation: \(codexAvailable).")
    }
}
