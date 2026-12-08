import CryptoKit
import Foundation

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
        let nextAction = "luma-workbench-tool://agent-review"
    }

    struct Snapshot {
        let report: Report
        let candidates: [AgentArtifact]
    }

    static func scan(product: String? = nil, scanner: AgentArtifactScanner = .init()) throws -> Snapshot {
        if let product, !AgentProductRule.all.contains(where: { $0.id == product }) {
            throw NSError(domain: "MaintenanceReview", code: 2, userInfo: [NSLocalizedDescriptionKey: "Unknown agent product"])
        }
        return summarize(scanner.artifacts(product: product))
    }

    static func summarize(_ artifacts: [AgentArtifact], now: Date = Date()) -> Snapshot {
        let candidates = artifacts.filter { $0.state == .selectable && $0.complete }
        let signature = candidates.map { $0.id + "|" + $0.signature }.sorted().joined(separator: "\n")
        let digest = SHA256.hash(data: Data(signature.utf8)).map { String(format: "%02x", $0) }.joined()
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
                                       reviewableCount: candidates.count, products: products), candidates: candidates)
    }

    static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(value)
    }
}
