import CryptoKit
import Foundation


/// A handoff carries only catalog scope and a fingerprint. Opening it never selects files.
struct MaintenanceReviewLink: Equatable, Hashable {
    let product: String?
    let revision: String

    static func validRevision(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    var address: String {
        var components = URLComponents()
        components.scheme = "luma-workbench-tool"
        components.host = "agent-review"
        var query = [URLQueryItem(name: "revision", value: revision)]
        if let product { query.append(URLQueryItem(name: "product", value: product)) }
        components.queryItems = query
        return components.string!
    }

    init(product: String?, revision: String) {
        self.product = product
        self.revision = revision
    }

    init?(url: URL) {
        guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
              c.scheme == "luma-workbench-tool", c.host == "agent-review", c.user == nil, c.password == nil,
              c.port == nil, c.fragment == nil, c.path.isEmpty || c.path == "/",
              let query = c.queryItems, (1...2).contains(query.count),
              query.allSatisfy({ $0.name == "revision" || $0.name == "product" }),
              Set(query.map(\.name)).count == query.count,
              let revision = query.first(where: { $0.name == "revision" })?.value,
              Self.validRevision(revision) else { return nil }
        if let item = query.first(where: { $0.name == "product" }) {
            guard let id = item.value, AgentProductRule.all.contains(where: { $0.id == id }) else { return nil }
            self.product = id
        } else { self.product = nil }
        self.revision = revision
    }
}

/// Export catalog IDs and decisions only. The UI keeps file identities separately for revalidation.
enum MaintenanceReview {
    struct Reason: Encodable, Identifiable {
        let state: AgentArtifactState
        let count: Int
        let measuredBytes: Int64
        var id: String { state.rawValue }
    }

    struct Product: Encodable, Identifiable {
        let id: String
        let name: String
        let reviewableBytes: Int64
        let reviewableCount: Int
        let keptCount: Int
        let partialCount: Int
        let reasons: [Reason]
    }

    struct Report: Encodable {
        let schemaVersion = 1
        let observedAt: Date
        /// Stable for the same candidates and identities, independent of scan time and order.
        let candidateRevision: String
        let reviewableBytes: Int64
        let reviewableCount: Int
        let products: [Product]
        let nextAction: String
    }

    struct Snapshot {
        let report: Report
        let candidates: [AgentArtifact]
        let artifacts: [AgentArtifact]
    }

    static func scan(product: String? = nil, scanner: AgentArtifactScanner = .init()) throws -> Snapshot {
        if let product, !AgentProductRule.all.contains(where: { $0.id == product }) {
            throw NSError(domain: "MaintenanceReview", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unknown agent product"])
        }
        return summarize(scanner.artifacts(product: product), product: product)
    }

    static func summarize(_ artifacts: [AgentArtifact], product: String? = nil, now: Date = Date()) -> Snapshot {
        let candidates = artifacts.filter { $0.state == .selectable && $0.complete }
        let signature = candidates.map { $0.id + "|" + $0.signature }.sorted().joined(separator: "\n")
        let digest = SHA256.hash(data: Data(((product ?? "*") + "\n" + signature).utf8)).map { String(format: "%02x", $0) }.joined()
        var products: [Product] = []
        for (id, items) in Dictionary(grouping: artifacts, by: \.product) {
            let ready = candidates.filter { $0.product == id }
            var reasons: [Reason] = []
            for (state, rows) in Dictionary(grouping: items, by: \.state) {
                let measured = rows.reduce(Int64(0)) { $0 + $1.allocatedBytes }
                reasons.append(Reason(state: state, count: rows.count, measuredBytes: measured))
            }
            reasons.sort { $0.id < $1.id }
            let bytes = ready.reduce(Int64(0)) { $0 + $1.allocatedBytes }
            let name = AgentProductRule.all.first { $0.id == id }?.name ?? id
            products.append(Product(id: id, name: name, reviewableBytes: bytes, reviewableCount: ready.count,
                                    keptCount: items.count - ready.count, partialCount: items.filter { !$0.complete }.count,
                                    reasons: reasons))
        }
        products.sort {
            $0.reviewableBytes != $1.reviewableBytes ? $0.reviewableBytes > $1.reviewableBytes : $0.id < $1.id
        }
        return Snapshot(report: Report(observedAt: now, candidateRevision: digest,
                                       reviewableBytes: candidates.reduce(0) { $0 + $1.allocatedBytes },
                                       reviewableCount: candidates.count, products: products,
                                       nextAction: MaintenanceReviewLink(product: product, revision: digest).address), candidates: candidates, artifacts: artifacts)
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
}
