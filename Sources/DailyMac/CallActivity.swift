import Foundation
import SQLite3

struct CallActivityReport: Encodable {
    struct Ranking: Encodable, Identifiable {
        let source, kind, name: String
        let calls: Int
        var id: String { [source,kind,name].joined(separator:"/") }
    }
    struct Day: Encodable { let date: Date; let calls: Int }
    struct InventoryRow: Encodable, Identifiable {
        let source, kind, name: String
        let observed: Int?
        var id: String { [source, kind, name].joined(separator: "/") }
    }
    struct Coverage: Encodable, Identifiable {
        let client: String
        let logs, sqliteRows, events: Int
        var id: String { client }
    }
    var clientCoverage: [Coverage]
    var installed: [InventoryRow]
    var omittedInstallations: Int
    var ranking: [Ranking]
    let daily: [Day]
    let inspectedLogs, inspectedBytes: Int
    let limited: Bool
    let noObservedClaudeSkills: [String]
    let inspectedOpenCodeRows, omittedRankingRows, omittedSkillRows: Int
    let days: Int
}

enum CallActivity {
    private struct Key: Hashable { let source, kind, name: String }
    private struct Bucket {
        var counts: [Key:Int] = [:], daily: [Date:Int] = [:], ids = Set<String>()
        var bytes = 0, files = 0, openCodeRows = 0, limited = false
        var sampled: [String:Int] = [:]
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
    static func report(home:URL = FileManager.default.homeDirectoryForCurrentUser, now:Date = Date(), calendar:Calendar = .current, detailLimit: Int = .max, project: URL? = nil, days: Int = 7, source: String? = nil) throws -> CallActivityReport {
        let start = calendar.startOfDay(for:now)
        guard [0, 7, 30, 90].contains(days),
              source.map({ ["Codex", "Claude Code", "OpenCode"].contains($0) }) ?? true else { throw POSIXError(.EINVAL) }
        let since = days == 0 ? Date.distantPast : calendar.date(byAdding: .day, value: 1 - days, to: start) ?? start
        var bucket = Bucket(since:since,now:now,calendar:calendar)
        let index = SessionLibrary.scan(home:home)
        bucket.limited = index.limited || index.inaccessible
        let rows = index.rows.filter { $0.modified >= since && (source == nil || $0.source.rawValue == source) }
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
                bucket.bytes += data.count; bucket.files += 1; bucket.sampled[row.source.rawValue, default: 0] += 1; bucket.limited = bucket.limited || offset > 0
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
                        let skill: String?
                        if ["skill", "use_skill", "load_skill"].contains(name.lowercased()), let raw = payload["arguments"] as? String,
                           let args = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String:Any] {
                            skill = (args["name"] ?? args["skill"]) as? String
                        } else { skill = nil }
                        bucket.add(source:"Codex",id:id,tool:tool,skill:skill,at:date)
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
        if source == nil || source == "OpenCode" { try openCode(home:home,bucket:&bucket) }
        let catalog = configured(home: home, project: project, limited: &bucket.limited)
        let skills = catalog.filter { $0.source == "Claude Code" && $0.kind == "Skill" }.map(\.name)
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
        let dates = days == 0 ? bucket.daily.keys.sorted() : (0..<days).compactMap { calendar.date(byAdding:.day,value:$0,to:since) }
        let unobserved = skills.filter { !observed.contains($0) }.sorted()
        let cap = max(0, detailLimit)
        let coverage: [CallActivityReport.Coverage] = ["Codex", "Claude Code", "OpenCode"].map { client in
            let calls = ranking.filter { $0.source == client }.reduce(0) { $0 + $1.calls }
            return .init(client: client, logs: bucket.sampled[client] ?? 0, sqliteRows: client == "OpenCode" ? bucket.openCodeRows : 0, events: calls)
        }
        var callsByRegistration: [Key:Int] = [:]
        var ambiguous = Set<Key>()
        for row in ranking {
            if row.kind == "Skill" { callsByRegistration[Key(source: row.source, kind: "Skill", name: row.name), default: 0] += row.calls; continue }
            let prefixed = row.name.hasPrefix("mcp__")
            guard prefixed || row.source == "OpenCode" else { continue }
            let tool = prefixed ? String(row.name.dropFirst(5)) : row.name
            let separator = prefixed ? "__" : "_"
            var matches: [Key] = [], start = tool.startIndex
            while start < tool.endIndex, let range = tool.range(of: separator, range: start..<tool.endIndex) {
                let key = Key(source: row.source, kind: "MCP", name: String(tool[..<range.lowerBound]))
                if catalog.contains(key) { matches.append(key) }
                start = range.upperBound
            }
            if matches.count == 1 { callsByRegistration[matches[0], default: 0] += row.calls }
            else if matches.count > 1 { ambiguous.formUnion(matches) }
        }
        let installs = catalog.map { entry -> CallActivityReport.InventoryRow in
            let value = callsByRegistration[entry]
            let records = coverage.first { $0.client == entry.source }?.events ?? 0
            let unknown = records == 0 || (entry.source == "Codex" && entry.kind == "Skill") || ambiguous.contains(entry)
            let count: Int? = value ?? (unknown ? nil : 0)
            return .init(source: entry.source, kind: entry.kind, name: entry.name, observed: count)
        }.sorted { ($0.source, $0.kind, $0.name) < ($1.source, $1.kind, $1.name) }
        return .init(clientCoverage: coverage, installed: Array(installs.prefix(cap)), omittedInstallations: max(0, installs.count - cap), ranking:Array(ranking.prefix(cap)),daily:dates.map { .init(date:$0,calls:bucket.daily[$0] ?? 0) },inspectedLogs:bucket.files,inspectedBytes:bucket.bytes,
                     limited:bucket.limited,noObservedClaudeSkills:Array(unobserved.prefix(cap)),
                     inspectedOpenCodeRows:bucket.openCodeRows, omittedRankingRows:max(0, ranking.count - cap),
                     omittedSkillRows:max(0, unobserved.count - cap), days: days)
    }

    private static func configured(home: URL, project: URL?, limited: inout Bool) -> Set<Key> {
        let fm = FileManager.default
        var registrations = Set<Key>()
        func insert(_ name: String, _ client: String, _ type: String) {
            if safeName(name), registrations.count < 4096 { registrations.insert(Key(source: client, kind: type, name: name)) }
            else { limited = true }
        }
        func bytes(_ url: URL) -> Data? {
            guard fm.fileExists(atPath: url.path) else { return nil }
            guard url.resolvingSymlinksInPath().standardizedFileURL.path == url.standardizedFileURL.path,
                  let file = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), file.isRegularFile == true,
                  let size = file.fileSize, size <= 2 * 1024 * 1024, let handle = try? FileHandle(forReadingFrom: url) else { limited = true; return nil }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: size + 1), data.count == size else { limited = true; return nil }
            return data
        }
        func jsonServers(_ file: URL, _ client: String, _ field: String) {
            guard let data = bytes(file) else { return }
            guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { limited = true; return }
            let servers = obj[field] as? [String: Any] ?? [:]
            for (name, value) in servers where value is [String: Any] { insert(name, client, "MCP") }
            if client == "Claude Code", let project, let projects = obj["projects"] as? [String: [String: Any]],
               let local = projects[project.standardizedFileURL.path]?["mcpServers"] as? [String: Any] {
                for (name, value) in local where value is [String: Any] { insert(name, client, "MCP") }
            }
        }
        func tomlServers(_ file: URL) {
            guard let data = bytes(file), let text = String(data: data, encoding: .utf8) else { return }
            let pattern = #"^\s*\[\s*mcp_servers\s*\.\s*(?:([A-Za-z0-9_-]+)|"([A-Za-z0-9_.-]+)"|'([A-Za-z0-9_.-]+)')\s*\]\s*(?:#.*)?$"#
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return }
            for raw in text.components(separatedBy: .newlines) {
                let ns = raw as NSString
                guard let match = regex.firstMatch(in: raw, range: NSRange(location:0,length:ns.length)) else { continue }
                for i in 1..<match.numberOfRanges where match.range(at:i).location != NSNotFound { insert(ns.substring(with:match.range(at:i)), "Codex", "MCP") }
            }
        }
        func skills(_ base: URL, _ clients: [String]) {
            guard fm.fileExists(atPath: base.path) else { return }
            guard base.resolvingSymlinksInPath().standardizedFileURL.path == base.standardizedFileURL.path,
                  let enumerator = fm.enumerator(at: base, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles,.skipsSubdirectoryDescendants]) else { limited = true; return }
            for (index, element) in enumerator.enumerated() {
                if index >= 1000 || Task.isCancelled { limited = true; break }
                guard let url = element as? URL, safeName(url.lastPathComponent),
                      fm.fileExists(atPath:url.appending(path:"SKILL.md").path) else { continue }
                for client in clients { insert(url.lastPathComponent, client, "Skill") }
            }
        }
        tomlServers(home.appending(path: ".codex/config.toml"))
        jsonServers(home.appending(path: ".claude.json"), "Claude Code", "mcpServers")
        jsonServers(home.appending(path: ".config/opencode/opencode.json"), "OpenCode", "mcp")
        if fm.fileExists(atPath: home.appending(path: ".config/opencode/opencode.jsonc").path) { limited = true }
        skills(home.appending(path: ".agents/skills"), ["Codex", "OpenCode"])
        skills(home.appending(path: ".codex/skills"), ["Codex"])
        skills(home.appending(path: ".claude/skills"), ["Claude Code", "OpenCode"])
        skills(home.appending(path: ".config/opencode/skills"), ["OpenCode"])
        if let project {
            tomlServers(project.appending(path: ".codex/config.toml"))
            jsonServers(project.appending(path: ".mcp.json"), "Claude Code", "mcpServers")
            jsonServers(project.appending(path: "opencode.json"), "OpenCode", "mcp")
            if fm.fileExists(atPath: project.appending(path: "opencode.jsonc").path) { limited = true }
            skills(project.appending(path: ".agents/skills"), ["Codex", "OpenCode"])
            skills(project.appending(path: ".claude/skills"), ["Claude Code", "OpenCode"])
            skills(project.appending(path: ".opencode/skills"), ["OpenCode"])
        }
        return registrations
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
                                                 substr(json_extract(data,'$.callID'),1,512),
                                                 CASE WHEN json_extract(data,'$.tool')='skill' THEN substr(json_extract(data,'$.state.input.name'),1,161) END) END END,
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
                        if let fields = (try? JSONSerialization.jsonObject(with:bytes)) as? [Any], fields.count == 3,
                           let name = fields[0] as? String, let rowID = sqlite3_column_text(cursor,0) {
                            let key = fields[1] as? String ?? String(cString:rowID)
                            bucket.add(source:"OpenCode",id:key,tool:name,skill:fields[2] as? String,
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
