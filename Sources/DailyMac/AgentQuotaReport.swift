import Foundation

/// Decodes only the fields shared with local clients. Web sessions, account labels,
/// subscription identity notes and Keychain entries never enter the export.
enum AgentQuotaReport {
    static var sharedDefaults: UserDefaults {
        if Bundle.main.bundleIdentifier != nil { return .standard }
        return UserDefaults(suiteName: "org.lumaworkbench.DailyMac") ?? .standard
    }
    static let preference = "accountBook.shareQuotaWithAgents"
    private struct Book: Decodable {
        struct Row: Decodable {
            struct Metric: Codable {
                let title: String, value: Decimal, unit: String, kind: String
            }
            struct Snapshot: Decodable { let updated: Date, metrics: [Metric] }
            let provider: String, source: String
            let manualPercent: Decimal?, manualObserved: Date?, snapshot: Snapshot?
        }
        let profiles: [Row]
    }

    static func read(defaults: UserDefaults = sharedDefaults) throws -> Data {
        guard defaults.bool(forKey:preference) else {
            return Data(#"{"sharing":false,"accounts":[]}"#.utf8)
        }
        let rows = try defaults.data(forKey:"accountBook.v1").map { try JSONDecoder().decode(Book.self,from:$0).profiles } ?? []
        let iso = ISO8601DateFormatter()
        var result: [[String:Any]] = []
        for row in rows.prefix(40) {
            let manual = row.source == "manual"
            var record: [String:Any] = ["provider":row.provider,"source":row.source]
            if let date = manual ? row.manualObserved : row.snapshot?.updated { record["observedAt"] = iso.string(from:date) }
            let metrics = manual ? row.manualPercent.map { [Book.Row.Metric(title:"已用额度",value:$0,unit:"%",kind:"percentage")] } ?? [] : row.snapshot?.metrics ?? []
            record["metrics"] = metrics.prefix(8).map { ["title":String($0.title.prefix(70)),"value":NSDecimalNumber(decimal:$0.value),"unit":$0.unit,"kind":$0.kind] as [String:Any] }
            record["moreMetrics"] = metrics.count > 8
            result.append(record)
        }
        return try JSONSerialization.data(withJSONObject:["sharing":true,"accounts":result,"moreAccounts":rows.count > result.count])
    }
}
