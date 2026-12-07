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
        else if provider == .anthropic || provider == nil { return nil }
        else { write = 0 }
        guard write >= 0, write <= i - read, write == 0 || cacheWrite != nil else { return nil }
        return (Double(i-read-write)*input + Double(read)*cached + Double(write)*(cacheWrite ?? 0) + Double(o)*output)/1e6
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
