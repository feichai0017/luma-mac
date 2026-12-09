import Foundation

enum UsageHarnessEvents {
    private struct Meter: Decodable {
        let inputTokens, outputTokens: Int64
        let cacheReadTokens, cacheWriteTokens: Int64?
        var amounts: UsageAmounts? {
            UsageAgentSources.amounts(input: inputTokens, output: outputTokens, read: cacheReadTokens ?? 0, write: cacheWriteTokens ?? 0)
        }
    }

    private struct Kind: Decodable { let type: String }

    private struct Row: Decodable {
        let type: String
        let seq, time, version, inheritedEventCount: Int?
        let id, cwd: String?
        let isSeeded: Bool?
        let data: Payload?

        struct Payload: Decodable {
            let turn, step: Int?
            let role: String?
            let header: Header?
            let usage: Meter?
            let stream: [Part]?
        }
        struct Header: Decodable { let config: Config? }
        struct Config: Decodable { let provider, model: String? }
        struct Part: Decodable {
            let type: String
            let chunk: Chunk?
        }
        struct Chunk: Decodable { let type: String?; let usage: Meter? }
    }

    static func read(root: URL, scan: UsageAgentSources.Scan) -> [UsageObservation] {
        var result: [UsageObservation] = []
        var counted = Set<String>()
        var sessions: [URL] = []
        let logs = root.appendingPathComponent("sessions")
        for shard in scan.children(logs, directory: true) {
            for folder in scan.children(shard, directory: true) {
                let plain = folder.appendingPathComponent("session.v4.jsonl")
                let compressed = folder.appendingPathComponent("session.v4.jsonl.zstd")
                if UsageFileStamp.regular(compressed.path) != nil { sessions.append(compressed) }
                else if UsageFileStamp.regular(plain.path) != nil { sessions.append(plain) }
                else { scan.info.limited = true }
            }
        }
        // Recent writes first when the read budget is exhausted. The mtime is
        // never used as the date of a request.
        let ordered = sessions.map { ($0, UsageFileStamp.regular($0.path)?.seconds ?? 0) }.sorted { $0.1 > $1.1 }
        for (file, _) in ordered {
            guard scan.timeLeft() else { break }
            let id = file.deletingLastPathComponent().lastPathComponent
            guard !counted.contains(id), let value = scan.file(file, compressed: file.pathExtension == "zstd", decode: {
                parse($0, session: id)
            }) else { continue }
            if !value.limited || !value.events.isEmpty { counted.insert(id) }
            result += value.events
        }
        let projections = root.appendingPathComponent("storages/session_projcache/sessions")
        for file in scan.children(projections, directory: false) where file.pathExtension == "json" {
            guard scan.timeLeft() else { break }
            let id = file.deletingPathExtension().lastPathComponent
            guard !counted.contains(id),
                  let value = scan.file(file, decode: { projected($0, session: id) }) else { continue }
            result += value.events
        }
        return result
    }

    private static func parse(_ data: Data, session id: String) -> UsageAgentSources.Parsed {
        var parsed = UsageAgentSources.Parsed()
        let decoder = JSONDecoder()
        let sessionDigest = HarnessStatusEvidence.digest(id)
        var recognized = false, seeded = false, inherited = 0
        var model = "unknown", provider = "unknown", cwd: String?
        var last: (turn: Int, step: Int, index: Int)?
        var currentTurn: Int?
        var stepStart: (turn: Int, step: Int, ms: Int)?
        var seen = Set<Int>()
        let supported: Set<String> = ["session", "request/header", "session/end-seed", "llm/retry-started", "turn/start", "turn/end", "step/start", "step/end", "user/message", "assistant/attempt", "assistant/message"]
        UsageAgentSources.lines(data, { line in
            guard let kind = try? decoder.decode(Kind.self, from: line) else { parsed.unverified += 1; return }
            guard supported.contains(kind.type) else { return }
            guard let row = try? decoder.decode(Row.self, from: line) else { parsed.unverified += 1; return }
            if row.type == "session" {
                recognized = row.version == 4 && row.id == id
                seeded = row.isSeeded == true
                inherited = max(0, row.inheritedEventCount ?? 0)
                cwd = usageDirectory(row.cwd)
                return
            }
            guard recognized, let seq = row.seq, seq >= 0, seen.insert(seq).inserted else { return }
            if row.type == "session/end-seed" { seeded = false; inherited = 0; return }
            guard !seeded, seq > inherited || inherited == 0 else { return }
            if row.type == "turn/start" { currentTurn = row.data?.turn; return }
            if row.type == "turn/end" { currentTurn = nil; return }
            if row.type == "step/start" {
                if let turn = row.data?.turn, let step = row.data?.step, let ms = row.time, ms > 0 { stepStart = (turn, step, ms) }
                return
            }
            if row.type == "step/end" { stepStart = nil; return }
            if row.type == "request/header", let config = row.data?.header?.config {
                model = usageLabel(config.model, fallback: "unknown")
                provider = usageLabel(config.provider, fallback: "unknown")
                return
            }
            if row.type == "llm/retry-started", last?.turn == row.data?.turn, last?.step == row.data?.step {
                last = nil
                return
            }
            guard let ms = row.time, ms > 0 else { return }
            let key = "dsh|" + id + "|" + String(seq)
            let assistant = row.type == "assistant/message" || row.type == "assistant/attempt"
            let user = row.type == "user/message" && row.data?.role == "user"
            guard assistant || user else { return }
            // Match the official token-meter projection: the committed message
            // overrides its stream; the last usage chunk settles an attempt.
            let sample = (row.type == "assistant/message" ? row.data?.usage : nil)
                ?? row.data?.stream?.last(where: { $0.type == "chunk" && $0.chunk?.type == "usage" })?.chunk?.usage
            let amount = sample?.amounts
            // A request crossing midnight belongs to its start day, as in the
            // dated Harness projection. Older records may only have a settlement.
            let measuredAt: Int
            if amount != nil, let start = stepStart, start.turn == row.data?.turn,
               start.step == row.data?.step, start.ms <= ms { measuredAt = start.ms }
            else { measuredAt = ms }
            let at = Date(timeIntervalSince1970: Double(measuredAt) / 1000)
            let group = (row.data?.turn ?? currentTurn).map { "dsh|" + id + "|turn|" + String($0) }
            var event = UsageObservation(id: key, at: at, model: model, provider: provider,
                amounts: amount ?? .init(), cwd: cwd, activityOnly: amount == nil, activityGroup: group, usageSession: id)
            if assistant, amount != nil, provider == "deepseek-account" {
                event.harnessReceipt = .init(session: sessionDigest, seq: seq, settledMS: ms)
            }
            guard assistant, amount != nil, let turn = row.data?.turn, let step = row.data?.step else {
                parsed.events.append(event)
                if assistant && amount == nil { parsed.unverified += 1 }
                return
            }
            if let old = last, old.turn == turn, old.step == step {
                parsed.events[old.index] = event
            } else {
                last = (turn, step, parsed.events.count)
                parsed.events.append(event)
            }
        }, bad: { parsed.limited = true })
        if !recognized || seeded { parsed.limited = true }
        return parsed
    }

    /// dsh-context v7 stores local calendar days and a provider/model/effort
    /// breakdown. The whole-session tokenUsage row has no day and is never used.
    private struct Projected: Decodable {
        let version: Int
        let record: Record
        struct Record: Decodable { let identity: Identity; let rows: Rows }
        struct Identity: Decodable { let isSeeded: Bool; let inheritedEventCount: Int; let cwd: String? }
        struct Rows: Decodable { let contextActivity: Activity? }
        struct Activity: Decodable { let ver: Int; let val: Value }
        struct Value: Decodable { let days: [String: Day] }
        struct Day: Decodable {
            let requests: Int?
            let tokens: Int64?
            let cost: [String: [String: [String: Buckets]]]?
        }
        struct Buckets: Decodable { let uncached, cacheRead, cacheWrite, output: Int64 }
    }

    private static func projected(_ data: Data, session: String) -> UsageAgentSources.Parsed {
        var p = UsageAgentSources.Parsed()
        guard let doc = try? JSONDecoder().decode(Projected.self, from: data),
              doc.version == 7, let activity = doc.record.rows.contextActivity, activity.ver == 7,
              !doc.record.identity.isSeeded, doc.record.identity.inheritedEventCount == 0 else { p.limited = true; return p }
        let calendar = Calendar.current
        for (key, day) in activity.val.days {
            let parts = key.split(separator: "-").compactMap { Int($0) }
            guard let count = day.requests, count > 0, count <= 1_000_000,
                  parts.count == 3, let at = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  calendar.component(.day, from: at) == parts[2] else { continue }
            var totals = UsageAmounts(), labels: [(String, String)] = []
            var complete = true
            for (provider, models) in day.cost ?? [:] {
                for (model, efforts) in models {
                    labels.append((provider, model))
                    for b in efforts.values {
                        if let a = UsageAgentSources.amounts(input: b.uncached, output: b.output, read: b.cacheRead, write: b.cacheWrite) { totals.add(a) }
                        else { complete = false }
                    }
                }
            }
            complete = complete && !labels.isEmpty && totals.total == day.tokens
            totals.events = count
            if !complete { p.unverified += 1 }
            // Several models may share the day without per-model request counts.
            // Preserve the measured day total without inventing attribution.
            let label = labels.count == 1 ? labels[0] : ("unknown", "unknown")
            p.events.append(UsageObservation(id: "dsh-day|" + session + "|" + key, at: at,
                model: usageLabel(label.1, fallback: "unknown"), provider: usageLabel(label.0, fallback: "unknown"),
                amounts: complete ? totals : .init(), cwd: usageDirectory(doc.record.identity.cwd), activityOnly: !complete, usageSession: session))
        }
        return p
    }
}
