import Foundation

/// A separate opt-in for an SSH reader. Only typed metrics cross the machine boundary.
enum RemoteQuota {
    static let preference = "accountBook.shareQuotaWithRemoteMac"
    static let limit = 64 * 1024

    enum Use: String, Codable { case used, remaining }
    struct Metric: Codable {
        let use: Use?
        let kind: AccountMetric.Kind
        let value: Decimal
        let unit: String
        let windowMinutes: Int?
        let resetsAt: Date?
    }
    struct Account: Codable {
        let provider: AccountProvider
        let observedAt: Date?
        let metrics: [Metric]
    }
    struct Report: Codable {
        let schemaVersion: Int
        let sharing: Bool
        let accounts: [Account]
        let partial: Bool
    }
    static let units: Set<String> = ["%", "USD", "CNY", "credits", "Credits", "积分", "点", "次", "tokens", "请求"]

    static func report(defaults: UserDefaults = AgentQuotaReport.sharedDefaults) throws -> Report {
        guard defaults.bool(forKey: preference) else {
            return Report(schemaVersion: 1, sharing: false, accounts: [], partial: false)
        }
        struct Book: Decodable {
            struct Row: Decodable {
                let provider: String
                let source: String
                let snapshot: AccountSnapshot?
                let manualPercent: Decimal?
                let manualObserved: Date?
            }
            let profiles: [Row]
        }
        let profiles = try defaults.data(forKey: "accountBook.v1").map { try JSONDecoder().decode(Book.self, from: $0).profiles } ?? []
        var rows: [Account] = []
        var partial = profiles.count > 40
        for row in profiles.prefix(40) {
            guard let provider = AccountProvider(rawValue: row.provider) else { partial = true; continue }
            let manual = row.source == "manual"
            let fields: [AccountMetric] = manual ? row.manualPercent.map { [AccountMetric(title: "", value: $0, unit: "%", kind: .percentage)] } ?? [] : row.snapshot?.metrics ?? []
            let metrics = fields.prefix(8).compactMap { field -> Metric? in
                guard units.contains(field.unit), !field.value.isNaN else { return nil }
                let use: Use?
                if field.kind != .percentage { use = nil }
                else if manual || field.title.contains("已用") { use = .used }
                else if field.title.contains("剩余") { use = .remaining }
                else { use = nil }
                return Metric(use: use, kind: field.kind, value: field.value, unit: field.unit,
                              windowMinutes: field.window?.minutes, resetsAt: field.resetsAt)
            }
            if fields.count != metrics.count { partial = true }
            rows.append(Account(provider: provider, observedAt: manual ? row.manualObserved : row.snapshot?.updated, metrics: metrics))
        }
        return Report(schemaVersion: 1, sharing: true, accounts: rows, partial: partial)
    }

    static func export() throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(report())
    }

    static func decode(_ data: Data) throws -> Report {
        guard data.count <= limit else { throw CocoaError(.fileReadTooLarge) }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let report = try decoder.decode(Report.self, from: data)
        guard report.schemaVersion == 1, report.accounts.count <= 40, report.sharing || report.accounts.isEmpty,
              report.accounts.allSatisfy({ account in
                  account.metrics.count <= 8 && account.metrics.allSatisfy { units.contains($0.unit) && !$0.value.isNaN }
              }) else { throw CocoaError(.fileReadCorruptFile) }
        return report
    }

    static func sshArguments(host: String) -> [String]? {
        guard (1...253).contains(host.utf8.count), host.range(of: #"^(?:[A-Za-z0-9_][A-Za-z0-9._-]{0,63}@)?[A-Za-z0-9][A-Za-z0-9.-]*$"#,
            options: .regularExpression) == host.startIndex..<host.endIndex else { return nil }
        return ["-T", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
                "-o", "ForwardAgent=no", "-o", "ForwardX11=no", "-o", "ClearAllForwardings=yes", "-o", "PermitLocalCommand=no",
                "-o", "ControlMaster=no", "-o", "ControlPath=none", "-o", "ConnectTimeout=8", "-o", "RequestTTY=no",
                "--", host, "/opt/homebrew/bin/luma-mac-cli agent shared-quota --json"]
    }
}
