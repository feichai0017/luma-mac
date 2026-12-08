import Foundation

enum AccountAdviceReport {
    /// Only numeric evidence and client-local positions are shared. Labels, user-supplied window
    /// names, preference IDs, auth bindings and provider notes never appear in the result.
    static func read(defaults: UserDefaults = AgentQuotaReport.sharedDefaults, now: Date = Date()) throws -> Data {
        guard defaults.bool(forKey: AgentQuotaReport.preference) else {
            return Data(#"{"sharing":false,"clients":[]}"#.utf8)
        }
        let profiles = try defaults.data(forKey: "accountBook.v1").map {
            try JSONDecoder().decode(AccountBookState.self, from: $0).profiles
        } ?? []
        let iso = ISO8601DateFormatter()
        var clients: [[String: Any]] = []
        for (source, name) in [(AccountSource.codexLive, "codex"), (.claudeStatus, "claude")] {
            let advice = AccountAdvice(profiles: profiles, source: source, unavailable: [], now: now)
            let eligible = advice.rows.filter { if case .measured = $0.state { return true }; return false }.count
            var row: [String: Any] = ["client": name, "profileCount": advice.rows.count, "measuredCount": eligible]
            switch advice.outcome {
            case .insufficient: row["status"] = "insufficient"
            case .differentWindows: row["status"] = "different_windows"
            case .tied: row["status"] = "tied"
            case .exhausted: row["status"] = "exhausted"
            case .preferred(let id):
                if let index = advice.rows.firstIndex(where: { $0.id == id }),
                   case .measured(let reading) = advice.rows[index].state,
                   let date = advice.rows[index].profile.snapshot?.updated {
                    row["status"] = "preferred"
                    row["profilePosition"] = index + 1
                    row["minimumRemainingPercent"] = NSDecimalNumber(decimal: reading.remaining)
                    row["limitingWindowMinutes"] = reading.limitingWindowMinutes
                    row["resetsAt"] = iso.string(from: reading.resetsAt)
                    row["observedAt"] = iso.string(from: date)
                }
            }
            clients.append(row)
        }
        return try JSONSerialization.data(withJSONObject: ["sharing": true, "maxAgeSeconds": Int(AccountAdvice.maxAge), "clients": clients])
    }
}
