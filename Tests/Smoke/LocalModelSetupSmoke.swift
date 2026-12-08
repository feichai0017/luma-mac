import Foundation

@main
struct LocalModelSetupSmoke {
    static func main() async throws {
        let argv = CommandLine.arguments
        let scratch = URL(fileURLWithPath: argv[1])
        if argv[2] == "verify-native-history" || argv[2] == "verify-mixed-history" {
            let home = scratch.appendingPathComponent("private home")
            let history = SessionHistoryStore(folder: scratch.appendingPathComponent("history-index"))
            let status = try history.sync(home: home, environment: [:], profiles: [])
            guard status.unreadable == 0 else { fatalError("Unreadable local OpenCode database") }
            for term in ["Reply green.", "Fixture reply.", "Reply blue."] {
                let hits = try history.search(.init(text: term,sensitive: true), source: "OpenCode", project: "", field: SessionSearchScope.conversation.rawValue)
                guard let hit = hits.first(where: { $0.doc.session == argv[3] }) else { fatalError("Missing local session: " + term) }
                let original = try history.original(hit, home: home, environment: [:], profiles: [])
                precondition(original.contains(term))
                let script = try history.resumeScript(hit, home: home, environment: [:], profiles: [], temporary: scratch)
                let content = try String(contentsOf: script, encoding: .utf8)
                precondition(content.contains("--standalone") && content.contains("luma-ollama/fixture:small") && content.contains(argv[3]))
            }
            if argv[2] == "verify-mixed-history" {
                let hits = try history.search(.init(text:"Only in legacy tables.",sensitive:true),source:"OpenCode",project:"",field:SessionSearchScope.conversation.rawValue)
                precondition(hits.contains { $0.doc.session == "ses_legacy" })
                print("PASS mixed OpenCode database retains legacy-only history and uses native records for migrated IDs")
                return
            }
            print("PASS native OpenCode 2.x database → Luma full-history search → original messages and model-aware resume")
            return
        }
        let client = try LocalOllamaClient(host: argv[2])
        for bad in ["https://models.example", "http://user:pw@127.0.0.1", "http://localhost:0", "localhost/x", "127.0.0.1:11434?x=1"] {
            do { _ = try LocalOllamaClient(host: bad); preconditionFailure("accepted remote/invalid host") } catch {}
        }
        let tags = try await client.tags()
        precondition(tags.map(\.name) == ["fixture:small","no-tools","only-embeddings","remote-alias","updated"])
        let good = tags[0]
        try await client.verify(good, for: .openCode)
        try await client.verify(tags[1], for: .aider)
        for tag in [tags[1],tags[2],tags[3]] {
            do { try await client.verify(tag, for: .openCode); preconditionFailure("unusable model") } catch is OllamaSetupError {}
        }
        let old = OllamaLocalTag(name:"updated",digest:"old",size:5,remote_model:nil,remote_host:nil)
        do { try await client.verify(old, for: .aider); preconditionFailure("changed model") } catch is OllamaSetupError {}
        let path = URL(fileURLWithPath: argv[3]), localHome = scratch.appendingPathComponent("private home")
        func spec(_ target: LocalModelClient, _ version:Int) throws -> [String:Any] {
            let plan = try LocalModelLaunch(client:target,binary:path,major:version,modelName:good.name,server:client,home:localHome)
            try plan.profile?.save(home: localHome)
            return ["env":plan.environment,"args":plan.arguments,"terminal":plan.terminalCommand(directory:scratch.appendingPathComponent("work ' area"))]
        }
        let plans: [String: Any] = ["openCode1":try spec(.openCode,1),"openCode2":try spec(.openCode,2),"aider":try spec(.aider,0)]
        try JSONSerialization.data(withJSONObject:plans).write(to:scratch.appendingPathComponent("plans.json"),options:.atomic)
    }
}
