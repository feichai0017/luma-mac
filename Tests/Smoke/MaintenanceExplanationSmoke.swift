import Foundation

@main struct MaintenanceExplanationSmoke {
    static func main() async throws {
        let fact = MaintenanceExplanation.Fact(product: "codex", selectableBytes: 1024, protectedCount: 2, partialCount: 1)!
        precondition(MaintenanceExplanation.Fact(product: "/Users/private/path", selectableBytes: 1, protectedCount: 0, partialCount: 0) == nil)
        precondition(MaintenanceExplanation.Fact(product: "codex", selectableBytes: -2, protectedCount: 0, partialCount: 0) == nil)
        let rules = MaintenanceExplanation.rules([fact])
        precondition(rules.contains("Codex") && rules.contains("受保护") && rules.contains("未完整扫描"))
        precondition(!MaintenanceExplanation.rules([]).isEmpty)
        let numeric = try LocalOllamaClient(host: "localhost:11434", numericLoopback: true)
        precondition(numeric.endpoint.host == "127.0.0.1")
        let api = try LocalOllamaClient(host: CommandLine.arguments[1], numericLoopback: true)
        let tags = try await api.tags()
        precondition(!tags.contains(where: { $0.name == "remote:cloud" }))
        let model = tags.first { $0.name == "fixture:small" }!
        let result = try await MaintenanceExplanation.generate(facts: [fact], model: model, client: api)
        precondition(result == "本机解读。")
        func rejected(_ facts: [MaintenanceExplanation.Fact], _ tag: OllamaLocalTag) async -> Bool {
            do { _ = try await MaintenanceExplanation.generate(facts: facts, model: tag, client: api); return false }
            catch { return true }
        }
        for name in ["remote-alias", "too-large", "redirect", "incomplete", "embedding"] {
            let invalid = await rejected([fact], tags.first(where: { $0.name == name })!)
            precondition(invalid, name)
        }
        let duplicate = await rejected([fact, fact], model)
        precondition(duplicate)
        let gone = await rejected([fact], .init(name: model.name, digest: "previous", size: 5, remote_model: nil, remote_host: nil))
        precondition(gone)
        do { _ = try LocalOllamaClient(host: "https://example.org"); fatalError("accepted remote host") } catch {}
        print("Maintenance explanation: consent input contract, deterministic fallback, local verification, bounded response and redirect checks passed")
    }
}
