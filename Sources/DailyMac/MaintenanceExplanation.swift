import Foundation
#if canImport(FoundationModels) && compiler(>=6.2)
import FoundationModels
#endif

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

    enum SystemStatus: Equatable {
        case available, unsupportedOS, unsupportedDevice, disabled, notReady, languageUnavailable, unavailable
        var message: String {
            switch self {
            case .available: return "Apple Intelligence 可在本机生成解读。"
            case .unsupportedOS: return "系统模型需要 macOS 26 及支持 Foundation Models 的栖光构建。"
            case .unsupportedDevice: return "系统报告这台 Mac 无法使用 Apple Intelligence。"
            case .disabled: return "Apple Intelligence 尚未开启。"
            case .notReady: return "Apple Intelligence 的本机模型尚未就绪。"
            case .languageUnavailable: return "本机系统模型暂不支持中文解读。"
            case .unavailable: return "Apple Intelligence 当前不可用。"
            }
        }
    }

    static func systemStatus() -> SystemStatus {
        #if canImport(FoundationModels) && compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let model = SystemLanguageModel.default
            switch model.availability {
            case .available: return model.supportsLocale(Locale(identifier: "zh-Hans")) ? .available : .languageUnavailable
            case .unavailable(.deviceNotEligible): return .unsupportedDevice
            case .unavailable(.appleIntelligenceNotEnabled): return .disabled
            case .unavailable(.modelNotReady): return .notReady
            default: return .unavailable
            }
        }
        #endif
        return .unsupportedOS
    }

    private static let instructions = "你是栖光的本机维护助手。用最多三句中文解读这份本地汇总。selectableBytes 是可复核的字节数，protectedCount 是受保护项数，partialCount 是扫描不完整项数。只引用数据中已有的产品与数值；不要编造文件、风险或节省结果，不输出命令、链接或操作指令。"

    private static func prompt(_ facts: [Fact]) throws -> String {
        guard !facts.isEmpty, facts.count <= AgentProductRule.all.count, Set(facts.map(\.product)).count == facts.count else {
            throw OllamaSetupError("当前维护预览缺少可核对的汇总。")
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try encoder.encode(facts.sorted { $0.product < $1.product }), as: UTF8.self)
    }

    typealias SystemResponse = (_ instructions: String, _ prompt: String) async throws -> String

    private static func systemResponse(_ instructions: String, _ prompt: String) async throws -> String {
        #if canImport(FoundationModels) && compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let session = LanguageModelSession(model: SystemLanguageModel.default, tools: [], instructions: instructions)
            let response = try await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 240))
            return response.content
        }
        #endif
        throw OllamaSetupError(SystemStatus.unsupportedOS.message)
    }

    static func generateWithSystem(facts: [Fact], availability: () -> SystemStatus = systemStatus,
                                   respond: SystemResponse = systemResponse) async throws -> String {
        try Task.checkCancellation()
        let data = try prompt(facts)
        let status = availability()
        guard status == .available else { throw OllamaSetupError(status.message) }
        let text = try await respond(instructions, data)
        try Task.checkCancellation()
        return try checkedText(text)
    }

    private struct Generation: Encodable {
        struct Options: Encodable {
            let num_predict = 240
            let temperature = 0.2
        }
        let model: String
        let prompt: String
        let system = MaintenanceExplanation.instructions
        let stream = false
        let options = Options()
    }

    static func generate(facts: [Fact], model: OllamaLocalTag, client: LocalOllamaClient) async throws -> String {
        let data = try prompt(facts)
        try Task.checkCancellation()
        try await client.verify(model)
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        let body = Generation(model: model.name, prompt: data)
        struct Reply: Decodable { let done: Bool; let response: String }
        let reply = try await client.request("api/generate", json: try encoder.encode(body), limit: 32 * 1024,
                                             requestTimeout: 35, resourceTimeout: 45, as: Reply.self)
        try Task.checkCancellation()
        guard reply.done else { throw OllamaSetupError("本机模型未返回完整的解读。") }
        return try checkedText(reply.response)
    }

    private static func checkedText(_ response: String) throws -> String {
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 4096,
              !text.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) && $0 != "\n" && $0 != "\t" }) else {
            throw OllamaSetupError("本机模型未返回完整的简短解读。")
        }
        return text
    }
}
