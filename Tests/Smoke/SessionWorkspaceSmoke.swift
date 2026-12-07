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
        let cwd = try SessionLibrary.directory(row,home:root)
        precondition(cwd?.path == root.path && row.command == "claude --resume "+uuid.uuidString.lowercased())
        precondition(SessionTerminal.shellQuoted("a'b") == "'a'\\''b'")
        for client in ConnectClient.allCases {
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
        print("PASS session indices, bounded preview, tool deduplication, observed skills, symlink rejection, resume quoting")
    }
}
