import Darwin
import Foundation
import SQLite3

@main struct SessionHistorySmoke {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath:CommandLine.arguments[1]).resolvingSymlinksInPath()
        let home = root.appendingPathComponent("fixture")
        let index = SessionHistoryStore(folder:root.appendingPathComponent("cache/history"))
        func put(_ path:String, _ content:String) throws -> URL {
            let url = home.appendingPathComponent(path)
            try fm.createDirectory(at:url.deletingLastPathComponent(),withIntermediateDirectories:true)
            try Data(content.utf8).write(to:url)
            return url
        }
        func codex(_ text:String) -> String {
            let record:[String:Any] = ["type":"response_item","payload":["type":"message","role":"user","content":[["type":"input_text","text":text]]]]
            return String(decoding:try! JSONSerialization.data(withJSONObject:record),as:UTF8.self)
        }
        let old = "11111111-1111-1111-1111-111111111111"
        let claudeID = "22222222-2222-2222-2222-222222222222"
        let project = "/Projects/Atlas", env = [String:String]()
        let codexPath = ".codex/archived_sessions/2018/12/02/rollout-archive-" + old + ".jsonl"
        let head = #"{"type":"session_meta","payload":{"cwd":"/Projects/Atlas"}}"# + "\n"
        let archived = try put(codexPath,head + codex("旧档案，中文没有空格。NeedLe") + "\n" + codex("尾部尚无换行"))
        let claude = try put(".claude/projects/test/"+claudeID+".jsonl",
            #"{"type":"user","cwd":"/Projects/Harbor","message":{"role":"user","content":"初始提问"}}"# + "\n" +
            #"{"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"read","input":{"path":"工具参数——中文"}}]}}"# + "\n")
        _ = try put(".claude/projects/test/subagents/agent-jo.jsonl",
                    #"{"message":{"role":"assistant","content":"子代理原文"}}"# + "\n")
        try fm.setAttributes([.modificationDate:Date(timeIntervalSince1970:1)],ofItemAtPath:archived.path)
        let logs = home.appendingPathComponent(".codex/sessions/test")
        try fm.createDirectory(at:logs,withIntermediateDirectories:true)
        for i in 0...1001 {
            let id = String(format:"aaaaaaaa-0000-0000-0000-%012d",i)
            try Data((codex("short record \(i)")+"\n").utf8).write(to:logs.appendingPathComponent("rollout-sample-"+id+".jsonl"))
        }
        let external = root.appendingPathComponent("private.jsonl")
        try Data(codex("链接目标不允许收录").utf8).write(to:external)
        try fm.createSymbolicLink(at:logs.appendingPathComponent("rollout-link.jsonl"),withDestinationURL:external)
        let dbURL = OpenCodeDatabase.url(home:home,environment:env)
        try fm.createDirectory(at:dbURL.deletingLastPathComponent(),withIntermediateDirectories:true)
        var db:OpaquePointer?
        precondition(sqlite3_open(dbURL.path,&db)==SQLITE_OK)
        defer { sqlite3_close(db) }
        func sql(_ s:String) { precondition(sqlite3_exec(db,s,nil,nil,nil)==SQLITE_OK) }
        sql("""
        CREATE TABLE session(id TEXT PRIMARY KEY,title TEXT,directory TEXT,time_updated INTEGER,time_archived INTEGER);
        CREATE TABLE part(id TEXT PRIMARY KEY,message_id TEXT,session_id TEXT,data TEXT,time_created INTEGER,time_updated INTEGER);
        CREATE TABLE message(id TEXT PRIMARY KEY,session_id TEXT,data TEXT,time_created INTEGER,time_updated INTEGER);
        INSERT INTO session VALUES('ses_old','Open sample','/Projects/Atlas',1,NULL);
        INSERT INTO message VALUES('m1','ses_old','{"role":"assistant","error":{"detail":"错单"}}',1,1);
        INSERT INTO part VALUES('p1','m1','ses_old','{"type":"text","text":"很久以前的一条 OpenCode 记录"}',1,1);
        INSERT INTO part VALUES('p2','m1','ses_old','{"type":"tool","tool":"read","state":{"input":{"path":"源文件"},"status":"error","error":"文件出错"}}',2,2);
        """)
        sql("WITH RECURSIVE n(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM n WHERE x<505) INSERT INTO session SELECT 'ses_new'||x,'new','/Projects/Other',x+2,NULL FROM n")
        var profiles = [HistoryFiles.Profile]()
        for (provider,source) in [("codex","codexLive"),("claude","claudeStatus"),("opencode","opencodeGo")] {
            for label in ["Alpha","Beta"] {
                let profile = HistoryFiles.Profile(id:UUID(),provider:provider,source:source)
                profiles.append(profile)
                let dir = HistoryFiles.profileParent(home).appendingPathComponent(profile.id.uuidString.lowercased())
                try fm.createDirectory(at:dir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                if provider == "opencode" {
                    let sourceDir = dir.appendingPathComponent("opencode")
                    try fm.createDirectory(at:sourceDir,withIntermediateDirectories:true)
                    var isolated:OpaquePointer?
                    check(sqlite3_open(sourceDir.appendingPathComponent("opencode.db").path,&isolated)==SQLITE_OK)
                    let setup = """
                        CREATE TABLE session(id TEXT PRIMARY KEY,title TEXT,directory TEXT,time_updated INTEGER,time_archived INTEGER);
                        CREATE TABLE part(id TEXT PRIMARY KEY,message_id TEXT,session_id TEXT,data TEXT,time_created INTEGER,time_updated INTEGER);
                        CREATE TABLE message(id TEXT PRIMARY KEY,session_id TEXT,data TEXT,time_created INTEGER,time_updated INTEGER);
                        INSERT INTO session VALUES('ses_old','profile','/Projects/Profile',1,NULL);
                        INSERT INTO message VALUES('m1','ses_old','{"role":"assistant"}',1,1);
                        INSERT INTO part VALUES('p1','m1','ses_old','{"type":"text","text":"切换档案 \(label)"}',1,1);
                        """
                    check(sqlite3_exec(isolated,setup,nil,nil,nil)==SQLITE_OK); sqlite3_close(isolated)
                } else {
                    let child = provider == "codex" ? "sessions/rollout-"+old+".jsonl" : "projects/p/"+claudeID+".jsonl"
                    let file = dir.appendingPathComponent(child)
                    try fm.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
                    let content = provider == "codex" ? codex("切换档案 "+label) :
                        #"{"message":{"role":"user","content":"切换档案 \#(label)"}}"#
                    try Data((content+"\n").utf8).write(to:file)
                }
            }
        }
        func search(_ q:String, _ src:String = "", _ project:String = "", _ field:String = "", sensitive:Bool = false) throws -> [HistoryMatch] {
            try index.search(.init(text:q,sensitive:sensitive),source:src,project:project,field:field)
        }
        let t = Date()
        let first = try index.sync(home:home,environment:env,profiles:profiles)
        precondition(first.documents == 1517 && first.unreadable == 0,"Documents \(first.documents) unreadable \(first.unreadable)")
        func check(_ value:Bool,_ label:String = "") { precondition(value,label) }
        let c = try search("中文没有空格","Codex",project).first!
        check(c.doc.archived && c.doc.session == old)
        check(try index.original(c,home:home,environment:env,profiles:profiles).contains("NeedLe"))
        check(try search("needle").count == 1 && search("needle",sensitive:true).isEmpty)
        check(try search("错单").count == 1 && search("错","OpenCode","",SessionSearchScope.errors.rawValue).count == 2)
        check(try search("链接目标").isEmpty && search("子代理原文").count == 1)
        check(try search("工具参数","Claude Code","","工具参数").count == 1)
        check(try search("初始提问","Claude Code","Atlas").isEmpty)
        check(try search("源文件","OpenCode","","工具参数").count == 1)
        let oc = try search("很久以前","OpenCode",project).first!
        check(try index.original(oc,home:home,environment:env,profiles:profiles).contains("OpenCode 记录"))
        check(try search("Open sample","OpenCode","",SessionHistoryStore.metadata).count == 1)
        check(try search("short record").count == 41 && index.search(.init(text:"short record",sensitive:false),offset:1001,limit:40).count == 1)
        let second = try index.sync(home:home,environment:env,profiles:profiles)
        check(second.readBytes == 0 && second.records == first.records)
        let appended = "\n" + codex("新增一行，稍后可查") + "\n"
        let handle = try FileHandle(forWritingTo:archived); try handle.seekToEnd()
        try handle.write(contentsOf:Data(appended.utf8)); try handle.close()
        try fm.removeItem(at:claude)
        sql("UPDATE part SET data='{\"type\":\"text\",\"text\":\"本次修改\"}',time_updated=20 WHERE id='p1'")
        let third = try index.sync(home:home,environment:env,profiles:profiles)
        check(third.readBytes <= Int64(appended.utf8.count + codex("尾部尚无换行").utf8.count))
        check(try search("尾部尚无换行").count == 1 && search("新增一行").count == 1)
        check(try search("初始提问").isEmpty && search("很久以前").isEmpty && search("本次修改").count == 1)
        try Data((head+codex("覆盖后新记录")+"\n").utf8).write(to:archived,options:.atomic)
        _ = try index.sync(home:home,environment:env,profiles:profiles)
        check(try search("Needle").isEmpty && search("覆盖后新记录").count == 1)
        do { _ = try index.original(c,home:home,environment:env,profiles:profiles); preconditionFailure("stale file") } catch HistoryError.changed { }
        let attrs = try fm.attributesOfItem(atPath:index.folder.appendingPathComponent("history.sqlite").path)
        check((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        let all = try search("切换档案")
        check(all.count == 6 && Set(all.map { $0.doc.key }).count == 6)
        for match in all {
            let original = try index.original(match,home:home,environment:env,profiles:profiles)
            let script = try index.resumeScript(match,home:home,environment:env,profiles:profiles,temporary:home)
            let plan = try String(contentsOf:script,encoding:.utf8)
            let owner = profiles.first(where: { match.doc.key.contains($0.id.uuidString.lowercased()) })!
            check(plan.contains(owner.id.uuidString.lowercased()) && plan.contains(match.doc.session.lowercased()))
            check(plan.contains("unset ") && plan.contains(DefaultClientSwitch.variable(DefaultClientSwitch.Client(rawValue:owner.provider)!)))
            try fm.removeItem(at:script)
            check(original.contains(match.snippet))
        }
        let removed = profiles.removeLast()
        check(removed.provider == "opencode")
        _ = try index.sync(home:home,environment:env,profiles:profiles)
        check(try search("切换档案").count == 5 && search("本次修改","OpenCode").count == 1)
        let removedResult = all.first { $0.doc.key.contains(removed.id.uuidString.lowercased()) }!
        do { _ = try index.resumeScript(removedResult,home:home,environment:env,profiles:profiles,temporary:home); preconditionFailure("resume removed profile") } catch HistoryError.missing {}
        do { _ = try index.original(removedResult,home:home,environment:env,profiles:profiles); preconditionFailure("unregistered profile") } catch HistoryError.missing {}
        try index.purge()
        check(!fm.fileExists(atPath:index.folder.path) && fm.fileExists(atPath:archived.path))
        let suite = "org.lumaworkbench.history.fixture." + UUID().uuidString
        let defaults = UserDefaults(suiteName:suite)!
        defer { defaults.removePersistentDomain(forName:suite) }
        let watchHome = root.appendingPathComponent("watch")
        let log = watchHome.appendingPathComponent(".codex/sessions/rollout-test-" + old + ".jsonl")
        try fm.createDirectory(at:log.deletingLastPathComponent(),withIntermediateDirectories:true)
        try Data((codex("文件事件测试")+"\n").utf8).write(to:log)
        let controller = SessionHistoryController(store:index,defaults:defaults,home:watchHome,environment:[:])
        controller.attach()
        check(!fm.fileExists(atPath:index.folder.path) && !controller.enabled)
        controller.setEnabled(true)
        func until(_ check:() throws -> Bool) async throws {
            let end = Date().addingTimeInterval(16)
            while Date() < end {
                if try check() { return }
                try await Task.sleep(for:.milliseconds(120))
            }
            throw HistoryError.source
        }
        try await until { controller.progress?.documents == 1 }
        let append = try FileHandle(forWritingTo:log); try append.seekToEnd()
        try append.write(contentsOf:Data((codex("自动或增量") + "\n").utf8)); try append.close()
        try await until { try !search("自动或增量").isEmpty }
        controller.setEnabled(false)
        try await until { !controller.removing && !fm.fileExists(atPath:index.folder.path) }
        controller.detach()
        print("PASS \(first.documents) documents and \(first.records) index rows, archived files, >1000 JSONL and >500 SQL sessions, Unicode, project filters, source navigation, incremental append, edits/removals, six separate profiles, live FSEvents refresh and opt-out purge in \(String(format:"%.2f",-t.timeIntervalSinceNow))s")
    }
}
