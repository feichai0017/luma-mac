import Foundation
import SQLite3

struct CallActivityReport: Encodable {
    struct Ranking: Encodable, Identifiable {
        let source, kind, name: String
        let calls: Int
        var id: String { [source,kind,name].joined(separator:"/") }
    }
    struct Day: Encodable { let date: Date; let calls: Int }
    var ranking: [Ranking]
    let daily: [Day]
    let inspectedLogs, inspectedBytes: Int
    let limited: Bool
    let noObservedClaudeSkills: [String]
    let inspectedOpenCodeRows, omittedRankingRows, omittedSkillRows: Int
    let days = 7
}

enum CallActivity {
    private struct Key: Hashable { let source, kind, name: String }
    private struct Bucket {
        var counts: [Key:Int] = [:], daily: [Date:Int] = [:], ids = Set<String>()
        var bytes = 0, files = 0, openCodeRows = 0, limited = false
        let since: Date, now: Date, calendar: Calendar
        mutating func add(source:String, id:String, tool:String, skill:String?, at:Date) {
            guard at >= since, at <= now, !id.isEmpty, id.utf8.count < 512,
                  CallActivity.safeName(tool) else { return }
            let kind = skill != nil ? "Skill" : tool.lowercased().hasPrefix("mcp__") ? "MCP" : "工具"
            let name = skill.flatMap { CallActivity.safeName($0) ? $0 : nil } ?? tool
            guard ids.count < 50_000 else { limited = true; return }
            if ids.insert(source + "|" + id).inserted {
                counts[Key(source:source,kind:kind,name:name),default:0] += 1
                daily[calendar.startOfDay(for:at),default:0] += 1
            }
        }
    }
    private static func safeName(_ name:String) -> Bool {
        name.utf8.count <= 160 && !name.isEmpty && name.utf8.allSatisfy { c in
            (65...90).contains(c) || (97...122).contains(c) || (48...57).contains(c) || [45,46,47,58,95].contains(c)
        }
    }
    static func report(home:URL = FileManager.default.homeDirectoryForCurrentUser, now:Date = Date(), calendar:Calendar = .current, detailLimit: Int = .max) throws -> CallActivityReport {
        let start = calendar.startOfDay(for:now)
        let since = calendar.date(byAdding:.day,value:-6,to:start) ?? start
        var bucket = Bucket(since:since,now:now,calendar:calendar)
        let index = SessionLibrary.scan(home:home)
        bucket.limited = index.limited || index.inaccessible
        let rows = index.rows.filter { $0.modified >= since }
        bucket.limited = bucket.limited || rows.count > 80
        let plain = ISO8601DateFormatter(), fraction = ISO8601DateFormatter()
        fraction.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let logDeadline = DispatchTime.now().uptimeNanoseconds + 2_000_000_000
        logs: for row in rows.prefix(80) {
            try Task.checkCancellation()
            let remaining = 32 * 1024 * 1024 - bucket.bytes
            guard remaining > 0 else { bucket.limited = true; break }
            guard let (handle,size) = try? SessionLibrary.opened(row,home:home) else { bucket.limited = true; continue }
            let offset = max(0,size - Int64(min(1024*1024,remaining)))
            do {
                try handle.seek(toOffset:UInt64(offset))
                let data = try handle.read(upToCount:min(1024*1024,remaining)) ?? Data()
                bucket.bytes += data.count; bucket.files += 1; bucket.limited = bucket.limited || offset > 0
                for (i,line) in data.split(separator:10,omittingEmptySubsequences:false).enumerated() {
                    if i % 64 == 0 {
                        try Task.checkCancellation()
                        if DispatchTime.now().uptimeNanoseconds > logDeadline { bucket.limited = true; break logs }
                    }
                    guard offset == 0 || i != 0 else { continue }
                    if line.count > 256 * 1024 { bucket.limited = true; continue }
                    guard line.range(of:Data("tool_use".utf8)) != nil || line.range(of:Data("_call\"".utf8)) != nil,
                          let obj = (try? JSONSerialization.jsonObject(with:Data(line))) as? [String:Any],
                          let dateString = obj["timestamp"] as? String, let date = fraction.date(from:dateString) ?? plain.date(from:dateString) else { continue }
                    if row.source == .codex, obj["type"] as? String == "response_item", let payload = obj["payload"] as? [String:Any],
                       ["function_call","custom_tool_call"].contains(payload["type"] as? String ?? ""),
                       let id = payload["call_id"] as? String, let name = payload["name"] as? String {
                        let namespace = (payload["namespace"] as? String) ?? ""
                        let tool = namespace.hasPrefix("mcp__") ? (namespace + "__" + name) : name
                        bucket.add(source:"Codex",id:id,tool:tool,skill:nil,at:date)
                    } else if row.source == .claude, let message = obj["message"] as? [String:Any], message["role"] as? String == "assistant",
                              let blocks = message["content"] as? [[String:Any]] {
                        for block in blocks where block["type"] as? String == "tool_use" {
                            if let id = block["id"] as? String, let tool = block["name"] as? String {
                                let skill = tool == "Skill" ? (block["input"] as? [String:Any])?["skill"] as? String : nil
                                bucket.add(source:"Claude Code",id:id,tool:tool,skill:skill,at:date)
                            }
                        }
                    }
                }
            } catch is CancellationError { throw CancellationError() }
              catch { bucket.limited = true }
        }
        try openCode(home:home,bucket:&bucket)
        let skillsRoot = home.appending(path:".claude/skills")
        let skills: [String]
        if skillsRoot.standardizedFileURL.path == skillsRoot.resolvingSymlinksInPath().path,
           let entries = FileManager.default.enumerator(at:skillsRoot,includingPropertiesForKeys:[.isSymbolicLinkKey,.isDirectoryKey],options:[.skipsHiddenFiles,.skipsSubdirectoryDescendants]) {
            var found: [String] = []
            for (i,entry) in entries.enumerated() {
                if i % 32 == 0 { try Task.checkCancellation() }
                if i >= 1000 { bucket.limited = true; break }
                if let url = entry as? URL, let values = try? url.resourceValues(forKeys:[.isSymbolicLinkKey,.isDirectoryKey]),
                   values.isDirectory == true, values.isSymbolicLink == false, safeName(url.lastPathComponent),
                   FileManager.default.fileExists(atPath:url.appending(path:"SKILL.md").path) { found.append(url.lastPathComponent) }
            }
            skills = found
        } else { skills = [] }
        var ranking: [CallActivityReport.Ranking] = []
        var observed = Set<String>()
        for (key,count) in bucket.counts {
            ranking.append(.init(source:key.source,kind:key.kind,name:key.name,calls:count))
            if key.source == "Claude Code" && key.kind == "Skill" { observed.insert(key.name) }
        }
        ranking.sort { lhs,rhs in
            if lhs.calls == rhs.calls { return lhs.id < rhs.id }
            return lhs.calls > rhs.calls
        }
        let days = (0..<7).compactMap { calendar.date(byAdding:.day,value:$0,to:since) }
        let unobserved = skills.filter { !observed.contains($0) }.sorted()
        let cap = max(0, detailLimit)
        return .init(ranking:Array(ranking.prefix(cap)),daily:days.map { .init(date:$0,calls:bucket.daily[$0] ?? 0) },inspectedLogs:bucket.files,inspectedBytes:bucket.bytes,
                     limited:bucket.limited,noObservedClaudeSkills:Array(unobserved.prefix(cap)),
                     inspectedOpenCodeRows:bucket.openCodeRows, omittedRankingRows:max(0, ranking.count - cap),
                     omittedSkillRows:max(0, unobserved.count - cap))
    }

    private static func openCode(home:URL,bucket:inout Bucket) throws {
        let url = OpenCodeDatabase.url(home:home, environment:home == FileManager.default.homeDirectoryForCurrentUser ? ProcessInfo.processInfo.environment : [:])
        guard FileManager.default.fileExists(atPath:url.path) else { return }
        do {
            let db = try OpenCodeDatabase(url)
            // OpenCode indexes parts by session/message, not creation time. Descending
            // rowid visits at most cap + 1 rows without a full DB sort or JSON scan.
            let cap = 20_000
            let sql = """
                SELECT substr(id,1,512), time_created,
                       CASE WHEN time_created >= ?1 AND length(CAST(data AS BLOB)) <= 262144 AND json_valid(data)
                            THEN CASE WHEN json_extract(data,'$.type')='tool'
                                 THEN json_array(substr(json_extract(data,'$.tool'),1,161),
                                                 substr(json_extract(data,'$.callID'),1,512)) END END,
                       CASE WHEN time_created >= ?1 AND length(CAST(data AS BLOB)) > 262144 THEN 1 ELSE 0 END
                FROM part ORDER BY rowid DESC LIMIT \(cap + 1)
                """
            try db.statement(sql) { cursor in
                sqlite3_bind_int64(cursor,1,Int64(bucket.since.timeIntervalSince1970 * 1000))
                var code = sqlite3_step(cursor)
                while code == SQLITE_ROW {
                    try Task.checkCancellation()
                    guard bucket.openCodeRows < cap else { bucket.limited = true; break }
                    bucket.openCodeRows += 1
                    if sqlite3_column_int(cursor,3) != 0 { bucket.limited = true }
                    if let raw = sqlite3_column_blob(cursor,2) {
                        let bytes = Data(bytes:raw, count:Int(sqlite3_column_bytes(cursor,2)))
                        if let fields = (try? JSONSerialization.jsonObject(with:bytes)) as? [Any], fields.count == 2,
                           let name = fields[0] as? String, let rowID = sqlite3_column_text(cursor,0) {
                            let key = fields[1] as? String ?? String(cString:rowID)
                            bucket.add(source:"OpenCode",id:key,tool:name,skill:nil,
                                       at:Date(timeIntervalSince1970:Double(sqlite3_column_int64(cursor,1))/1000))
                        }
                    }
                    code = sqlite3_step(cursor)
                }
                try Task.checkCancellation()
                if code != SQLITE_DONE { bucket.limited = true }
            }
        } catch is CancellationError { throw CancellationError() } catch { bucket.limited = true }
    }
}
