import Foundation

enum MaintenanceExplanation {
    struct Fact: Encodable, Hashable, Sendable {
        let product: String
        let selectableBytes: Int64
        let protectedCount: Int
        let partialCount: Int

        private static let allowed = Set(AgentProductRule.all.map(\.id))
        init?(product: String, selectableBytes: Int64, protectedCount: Int, partialCount: Int) {
            guard Self.allowed.contains(product), selectableBytes >= 0, protectedCount >= 0, partialCount >= 0 else { return nil }
            self.product = product
            self.selectableBytes = selectableBytes
            self.protectedCount = protectedCount
            self.partialCount = partialCount
        }
    }

    static func rules(_ facts: [Fact]) -> String {
        guard !facts.isEmpty else { return "当前维护预览没有可解读的数据。" }
        var parts: [String] = []
        if let largest = facts.sorted(by: { $0.selectableBytes == $1.selectableBytes ? $0.product < $1.product : $0.selectableBytes > $1.selectableBytes }).first,
           largest.selectableBytes > 0 {
            let name = AgentProductRule.all.first { $0.id == largest.product }?.name ?? largest.product
            let bytes = ByteCountFormatter.string(fromByteCount: largest.selectableBytes, countStyle: .file)
            parts.append("\(name) 有 \(bytes) 可供审阅，在这次预览中占用最多。")
        } else { parts.append("本次预览中可选择的空间为零。") }
        let protected = facts.filter { $0.protectedCount > 0 }.count
        let partial = facts.filter { $0.partialCount > 0 }.count
        if protected > 0 { parts.append("\(protected) 款 Agent 含受保护项目。") }
        if partial > 0 { parts.append("\(partial) 款 Agent 有未完整扫描的项目，空间以当前已读部分为准。") }
        return parts.joined()
    }

    private struct Generation: Encodable {
        struct Options: Encodable {
            let num_predict = 240
            let temperature = 0.2
        }
        let model: String
        let prompt: String
        let system = "你是栖光的本机维护助手。用简短中文解释这份本地汇总。selectableBytes 是可审阅字节，protectedCount 是受保护项数，partialCount 是扫描不完整项数。只引用数据中存在的产品和数值。最多三句。不要编造文件、风险或节省结果，不输出命令、链接或操作指令。"
        let stream = false
        let options = Options()
    }

    static func generate(facts: [Fact], model: OllamaLocalTag, client: LocalOllamaClient) async throws -> String {
        guard !facts.isEmpty, facts.count <= AgentProductRule.all.count, Set(facts.map(\.product)).count == facts.count else {
            throw OllamaSetupError("当前维护预览缺少可核对的汇总。")
        }
        try Task.checkCancellation()
        try await client.verify(model)
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(facts.sorted { $0.product < $1.product })
        let body = Generation(model: model.name, prompt: String(decoding: data, as: UTF8.self))
        struct Reply: Decodable { let done: Bool; let response: String }
        let reply = try await client.request("api/generate", json: try encoder.encode(body), limit: 32 * 1024,
                                             requestTimeout: 35, resourceTimeout: 45, as: Reply.self)
        try Task.checkCancellation()
        let text = reply.response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard reply.done, !text.isEmpty, text.utf8.count <= 4096,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else {
            throw OllamaSetupError("本机模型未返回完整的简短解读。")
        }
        return text
    }
}
