import Foundation
import SQLite3

@main struct SessionWorkspaceSmoke {
    static func main() throws {
        let root = URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
        let f = FileManager.default
        func file(_ path:String,_ text:String) throws -> URL {
            let url = root.appending(path:path)
            try f.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(text.utf8).write(to:url)
            return url
        }
        let stamp = ISO8601DateFormatter().string(from:Date().addingTimeInterval(-5))
        let uuid = UUID()
        let claude = try file(".claude/projects/sample/"+uuid.uuidString+".jsonl",[
            #"{"cwd":"\#(root.path)","type":"user","message":{"role":"user","content":"fixture question"}}"#,
            #"{"type":"assistant","timestamp":"\#(stamp)","message":{"role":"assistant","content":[{"type":"text","text":"fixture answer"},{"type":"tool_use","name":"Skill","id":"one","input":{"skill":"review-kit"}},{"type":"thinking","thinking":"never show this"}]}}"#,
            #"{"type":"assistant","timestamp":"\#(stamp)","message":{"role":"assistant","content":[{"type":"tool_use","name":"Skill","id":"one","input":{"skill":"review-kit"}}]}}"#
        ].joined(separator:"\n"))
        _ = try file(".codex/sessions/rollout-fixture-"+UUID().uuidString+".jsonl",#"{"type":"response_item","timestamp":"\#(stamp)","payload":{"type":"function_call","name":"mcp__luma__luma_usage","call_id":"tool-id"}}"#)
        _ = try file(".claude/skills/review-kit/SKILL.md","test")
        _ = try file(".claude/skills/other/SKILL.md","test")
        try f.createSymbolicLink(at:claude.deletingLastPathComponent().appending(path:UUID().uuidString+".jsonl"),withDestinationURL:claude)
        let rows = SessionLibrary.scan(home:root)
        precondition(rows.rows.count == 2)
        let row = rows.rows.first { $0.uuid == uuid }!
        let preview = try SessionLibrary.preview(row,home:root)
        precondition(preview == ["你　fixture question","Claude Code　fixture answer"])
        let initialPage = try SessionLibrary.page(row,from:.init(),home:root)
        precondition(initialPage.messages == preview && initialPage.next == nil)
        let pagedID = UUID()
        let longBody = String(repeating:"v",count:6060)
        let pagedFixture = (0..<67).map { #"{"message":{"role":"user","content":"item-\#($0) \#(longBody)"}}"# }.joined(separator:"\n")
        let pagedPath = try file(".claude/projects/sample/"+pagedID.uuidString+".jsonl",String(repeating:"x",count:5*1024*1024)+"\n"+pagedFixture)
        let paged = LocalSession(source:.claude,uuid:pagedID,path:pagedPath,modified:Date(),archived:false)
        var next: SessionLibrary.Cursor? = .init(), collected:[String] = [], omitted = 0
        while let cursor = next {
            let batch = try SessionLibrary.page(paged,from:cursor,home:root)
            collected.append(contentsOf:batch.messages); omitted += batch.omitted; next = batch.next
        }
        precondition(omitted == 1 && collected.count == 67 && collected.last?.contains("item-66") == true)
        let cwd = try SessionLibrary.directory(row,home:root)
        precondition(cwd?.path == root.path && row.command == "claude --resume "+uuid.uuidString.lowercased())
        precondition(SessionTerminal.shellQuoted("a'b") == "'a'\\''b'")
        for client in ConnectClient.allCases {
            let key = "local-fixture-only"
            let spec = GatewayClientSpec(client:client,port:8766,model:"luma",key:key)!
            precondition(spec.executable == client.executable && spec.environment["LUMA_GATEWAY_KEY"] == key)
            precondition(!spec.arguments.joined(separator:" ").contains(key))
            precondition(GatewayClientSpec(client:client,port:8766,model:"luma\n",key:key) == nil)
            precondition(GatewayClientSpec(client:client,port:8766,model:"bad;cmd",key:key) == nil)
            switch client {
            case .codex:
                for field in ["wire_api=\"responses\"","supports_websockets=false","env_key=\"LUMA_GATEWAY_KEY\"","requires_openai_auth=false","127.0.0.1:8766/v1"] {
                    precondition(spec.arguments.joined(separator:" ").contains(field))
                }
            case .claude:
                precondition(spec.arguments == ["--model","luma"] && spec.environment["ANTHROPIC_BASE_URL"] == "http://127.0.0.1:8766")
                precondition(spec.environment["ANTHROPIC_API_KEY"] == key && spec.unset.contains("ANTHROPIC_AUTH_TOKEN") && spec.unset.contains("CLAUDE_CODE_OAUTH_TOKEN") && spec.unset.contains("ANTHROPIC_CUSTOM_HEADERS"))
            case .opencode:
                precondition(spec.arguments == ["--model","luma/luma"])
                let raw = spec.environment["OPENCODE_CONFIG_CONTENT"]!
                let config = try JSONSerialization.jsonObject(with:Data(raw.utf8)) as! [String:Any]
                let provider = (config["provider"] as! [String:[String:Any]])["luma"]!
                let options = provider["options"] as! [String:String]
                precondition(!raw.contains(key) && config["model"] as? String == "luma/luma")
                precondition(options["baseURL"] == "http://127.0.0.1:8766/v1" && options["apiKey"] == "{env:LUMA_GATEWAY_KEY}")
            }
            let config = AgentClientConfig.mcp(for:client,executable:"/some dir/Luma")
            precondition(config.contains("mcp"))
            let saved = SavedModelEndpoint(client:client,endpoint:"https://example.com/v1",model:"fixture-model",env:"FIXTURE_KEY")
            precondition(saved.command?.contains("fixture-model") == true)
            precondition(AgentClientConfig.model(for:client,endpoint:"http://external.example",model:"test",env:"KEY") == nil)
            precondition(AgentClientConfig.model(for:client,endpoint:"https://test:pwd@example.com",model:"test",env:"KEY") == nil)
        }
        let calls = try CallActivity.report(home:root)
        precondition(calls.ranking.count == 2 && calls.daily.map(\.calls).reduce(0,+) == 2 && calls.noObservedClaudeSkills == ["other"])
        try f.moveItem(at:claude,to:root.appending(path:"replaced"))
        try f.createSymbolicLink(at:claude,withDestinationURL:root.appending(path:"replaced"))
        do { _ = try SessionLibrary.preview(row,home:root); fatalError("symlink accepted") } catch {}
        print("PASS session indices, bounded preview, tool deduplication, observed skills, symlink rejection, resume quoting, three gateway launch profiles, secret-free arguments and credential precedence")
    }
}
