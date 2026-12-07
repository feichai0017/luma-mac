import Foundation
import Darwin

/// A bounded, read-only snapshot of token_count events in recent standard Codex sessions.
struct AccountLocalQuota: Codable, Equatable {
    static let cacheKey = "accountBook.codexQuota.v1"
    struct Window: Codable, Equatable {
        let title: String
        let used: Double
        let reset: Date?
    }
    let observed: Date
    let plan: String?
    let windows: [Window]

    static func latest(sessions: URL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".codex/sessions", isDirectory: true), now: Date = Date()) -> Self? {
        let fm = FileManager.default
        let fileKeys: Set<URLResourceKey> = [.contentModificationDateKey, .isRegularFileKey, .isSymbolicLinkKey]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var files: [(url: URL, updated: Date)] = []
        func directory(_ url: URL) -> Bool {
            guard let info = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return info.isDirectory == true && info.isSymbolicLink != true
        }
        guard directory(sessions.deletingLastPathComponent()), directory(sessions) else { return nil }
        for daysBack in 0..<14 {
            guard let date = calendar.date(byAdding: .day, value: -daysBack, to: now) else { continue }
            let c = calendar.dateComponents([.year, .month, .day], from: date)
            guard let y = c.year, let m = c.month, let d = c.day else { continue }
            let year = sessions.appendingPathComponent(String(y), isDirectory: true)
            let month = year.appendingPathComponent(String(format: "%02d", m), isDirectory: true)
            let day = month.appendingPathComponent(String(format: "%02d", d), isDirectory: true)
            guard directory(year), directory(month), directory(day),
                  let listing = try? fm.contentsOfDirectory(at: day, includingPropertiesForKeys: Array(fileKeys), options: [.skipsHiddenFiles]) else { continue }
            for url in listing where url.lastPathComponent.hasPrefix("rollout-") && url.pathExtension == "jsonl" {
                guard let info = try? url.resourceValues(forKeys: fileKeys), info.isSymbolicLink != true,
                      info.isRegularFile == true, let updated = info.contentModificationDate else { continue }
                files.append((url, updated))
            }
        }
        var newest: Self?
        for entry in files.sorted(by: { $0.updated > $1.updated }).prefix(18) {
            guard let tail = readTail(entry.url) else { continue }
            for line in tail.split(separator: 10).reversed() {
                guard line.range(of: Data("\"token_count\"".utf8)) != nil,
                      line.range(of: Data("\"rate_limits\"".utf8)) != nil, let value = parse(Data(line)),
                      value.observed <= now.addingTimeInterval(300),
                      newest.map({ value.observed > $0.observed }) ?? true else { continue }
                newest = value
            }
        }
        return newest
    }

    private static func readTail(_ url: URL) -> Data? {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0 else { return nil }
        let cap = 384 * 1024
        let offset = max(0, info.st_size - Int64(cap))
        do {
            try handle.seek(toOffset: UInt64(offset))
            guard let data = try handle.read(upToCount: cap) else { return nil }
            if offset > 0 {
                guard let split = data.firstIndex(of: 10) else { return nil }
                return Data(data.suffix(from: data.index(after: split)))
            }
            return data
        } catch { return nil }
    }

    static func parse(_ data: Data) -> Self? {
        struct Event: Decodable {
            struct Payload: Decodable {
                struct Limits: Decodable {
                    struct Period: Decodable { let used_percent: Double; let window_minutes: Int?; let resets_at: Int64? }
                    let primary, secondary: Period?
                    let plan_type, limit_id: String?
                }
                let type: String
                let rate_limits: Limits?
            }
            let type, timestamp: String
            let payload: Payload
        }
        guard let row = try? JSONDecoder().decode(Event.self, from: data), row.type == "event_msg",
              row.payload.type == "token_count", let limits = row.payload.rate_limits,
              limits.limit_id == nil || limits.limit_id == "codex" else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let observed = formatter.date(from: row.timestamp) ?? ISO8601DateFormatter().date(from: row.timestamp) else { return nil }
        var windows: [Window] = []
        for (fallback, period) in [("主窗口", limits.primary), ("次窗口", limits.secondary)] {
            guard let period, period.used_percent.isFinite, (0...100).contains(period.used_percent) else { continue }
            var title = fallback
            if let minutes = period.window_minutes, minutes > 0 {
                if minutes.isMultiple(of: 1440) { title = "\(minutes / 1440) 天窗口" }
                else if minutes.isMultiple(of: 60) { title = "\(minutes / 60) 小时窗口" }
                else { title = "\(minutes) 分钟窗口" }
            }
            let reset = period.resets_at.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0)) : nil }
            windows.append(.init(title: title, used: period.used_percent, reset: reset))
        }
        guard !windows.isEmpty else { return nil }
        let plan = limits.plan_type.flatMap { ["free", "go", "plus", "pro", "team", "business", "enterprise", "edu"].contains($0.lowercased()) ? $0.capitalized : nil }
        return .init(observed: observed, plan: plan, windows: windows)
    }
}
