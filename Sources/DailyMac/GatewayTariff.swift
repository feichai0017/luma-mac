import Foundation

struct GatewayTariff: Codable, Equatable, Identifiable {
    let provider: LocalGatewayProvider? // nil denotes a managed CPA execution.
    let model: String
    let input: Double
    let cached: Double
    let output: Double
    let cacheWrite: Double?
    var id: String { (provider?.rawValue ?? "CPA") + "/" + model }
    func validated() throws -> Self {
        let rates = [input,cached,output] + (cacheWrite.map { [$0] } ?? [])
        guard !model.isEmpty, model.utf8.count <= 160,
              model.range(of:#"^[A-Za-z0-9][A-Za-z0-9._:/-]*$"#,options:.regularExpression) != nil,
              rates.allSatisfy({ $0.isFinite && $0 >= 0 && $0 <= 1e9 }) else {
            throw GatewayPoolError("请输入有效模型 ID 及每百万 token 的非负美元单价。")
        }
        return self
    }

    func estimate(_ r: GatewayReceipt) -> Double? {
        guard let i = r.input, let o = r.output, let read = r.cacheRead,
              i >= 0, o >= 0, read >= 0, read <= i else { return nil }
        let write: Int
        if let w = r.cacheWrite { write = w }
        else if provider == .anthropic || (provider == .custom && r.track == .messages) || provider == nil { return nil }
        else { write = 0 }
        guard write >= 0, write <= i - read, write == 0 || cacheWrite != nil else { return nil }
        return estimate(uncachedInput: Int64(i - read - write), cacheRead: Int64(read),
                        cacheWritten: Int64(write), outputTokens: Int64(o))
    }

    func estimate(uncachedInput: Int64, cacheRead: Int64, cacheWritten: Int64, outputTokens: Int64) -> Double? {
        guard min(uncachedInput, cacheRead, cacheWritten, outputTokens) >= 0,
              cacheWritten == 0 || cacheWrite != nil else { return nil }
        return (Double(uncachedInput)*input + Double(cacheRead)*cached
                + Double(cacheWritten)*(cacheWrite ?? 0) + Double(outputTokens)*output) / 1e6
    }

    static func standardOpenAI(model: String) -> Self? {
        let base = model.replacingOccurrences(of: #"-20\d{2}-\d{2}-\d{2}$"#, with: "", options: .regularExpression)
        guard model == base || model == base + (base == "gpt-5-mini" ? "-2025-08-07" : "-2025-04-14") else { return nil }
        let rates: (Double, Double, Double)
        switch base {
        case "gpt-4.1": rates = (2, 0.5, 8)
        case "gpt-4.1-mini": rates = (0.4, 0.1, 1.6)
        case "gpt-4.1-nano": rates = (0.1, 0.025, 0.4)
        case "gpt-5-mini": rates = (0.25, 0.025, 2)
        default: return nil
        }
        return Self(provider: .openAI, model: model, input: rates.0, cached: rates.1, output: rates.2, cacheWrite: nil)
    }
}

final class GatewayTariffBook: @unchecked Sendable {
    static let shared = GatewayTariffBook(defaults:.standard)
    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key = "gateway.modelTariffs.v1"
    private var rates: [GatewayTariff]
    init(defaults: UserDefaults) {
        self.defaults = defaults
        rates = (defaults.data(forKey:key).flatMap { try? JSONDecoder().decode([GatewayTariff].self,from:$0) } ?? []).compactMap { try? $0.validated() }
    }
    func snapshot() -> [GatewayTariff] {
        lock.lock(); defer { lock.unlock() }
        return rates
    }
    func save(_ rate: GatewayTariff) throws {
        let rate = try rate.validated()
        lock.lock(); defer { lock.unlock() }
        var next = rates.filter { $0.id != rate.id }
        guard next.count < 256 else { throw GatewayPoolError("最多保存 256 条模型费率。") }
        next.append(rate)
        try persist(next)
    }
    func remove(_ rate: GatewayTariff) throws {
        lock.lock(); defer { lock.unlock() }
        try persist(rates.filter { $0.id != rate.id })
    }
    private func persist(_ next: [GatewayTariff]) throws {
        let sorted = next.sorted { $0.id < $1.id }
        defaults.set(try JSONEncoder().encode(sorted),forKey:key)
        rates = sorted
    }
}
