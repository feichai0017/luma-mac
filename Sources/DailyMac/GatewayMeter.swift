import CoreFoundation
import Foundation

struct GatewayReceipt: Codable, Identifiable {
    var id = UUID()
    var started = Date()
    let identity: UUID?
    let provider: LocalGatewayProvider?
    let track: GatewayTrack?
    let requested: String
    var model: String?
    var forwarded: String?
    var complete: Bool?
    var node: String?
    var cpaAccount: String?
    var fromCPA: Bool?
    var status = 502
    var duration = 0.0
    var input: Int?
    var output: Int?
    var cacheRead: Int?
    var cacheWrite: Int?
    var reportedUSD: Double?
    var estimatedUSD: Double?
    var customTariff: GatewayTariff?
}

struct GatewayMeter {
    static let cap = 2 * 1024 * 1024
    var receipt: GatewayReceipt
    private var buffer = Data()
    private var event = Data()
    private var dropping = false
    private var oversizedLine = false
    private var stream = false
    private var standardTier = true
    private let tariffs: [String:GatewayTariff]

    init(route: GatewayRoute, track: GatewayTrack, requested: String, forwarded: String? = nil, requestedTier: String? = nil, tariffs: [GatewayTariff] = GatewayTariffBook.shared.snapshot()) {
        self.tariffs = Dictionary(tariffs.filter { $0.provider == route.provider }.map { ($0.model,$0) },uniquingKeysWith:{ _,last in last })
        receipt = .init(identity:route.identity, provider:route.provider, track:track, requested:requested)
        receipt.forwarded = forwarded == requested ? nil : forwarded
        standardTier = requestedTier.map { ["default","standard","auto"].contains($0) } ?? true
    }

    mutating func begin(mime: String) { stream = mime == "text/event-stream" }

    mutating func feed(_ data: Data) {
        if !stream {
            if !dropping && data.count <= Self.cap - buffer.count { buffer.append(data) }
            else { dropping = true; buffer.removeAll() }
            return
        }
        var start = data.startIndex
        while start < data.endIndex {
            let newline = data[start...].firstIndex(of: 10)
            let end = newline ?? data.endIndex
            if end - start > Self.cap - buffer.count { dropping = true; oversizedLine = true; buffer.removeAll() }
            if !oversizedLine { buffer.append(data[start..<end]) }
            guard let newline else { return }
            if !oversizedLine { consumeLine() }
            buffer.removeAll(keepingCapacity:true)
            oversizedLine = false
            start = data.index(after:newline)
        }
    }

    private mutating func consumeLine() {
        if buffer.last == 13 { buffer.removeLast() }
        if buffer.isEmpty {
            if !dropping && !event.isEmpty { absorb(event) }
            dropping = false
            event.removeAll(keepingCapacity:true)
        } else if !dropping && buffer.starts(with:[100,97,116,97,58]) {
            let field = buffer.dropFirst(5)
            let payload = field.first == 32 ? field.dropFirst() : field
            if payload.count + 1 > Self.cap - event.count { dropping = true; event.removeAll(); return }
            if !event.isEmpty { event.append(10) }
            event.append(contentsOf:payload)
        }
    }

    mutating func finish(status: Int, complete: Bool) -> GatewayReceipt {
        if complete {
            if stream {
                if !buffer.isEmpty && !oversizedLine { consumeLine() }
                if !dropping && !event.isEmpty { absorb(event) }
            } else if !dropping { absorb(buffer) }
        }
        receipt.status = status
        receipt.complete = complete
        receipt.duration = max(0, Date().timeIntervalSince(receipt.started))
        if complete && (200..<300).contains(status) && standardTier {
            if let rate = receipt.model.flatMap({ tariffs[$0] }) {
                receipt.customTariff = rate
                receipt.estimatedUSD = rate.estimate(receipt)
            } else { receipt.estimatedUSD = estimate() }
        }
        return receipt
    }

    private mutating func absorb(_ payload: Data) {
        guard let object = (try? JSONSerialization.jsonObject(with:payload)) as? [String:Any] else { return }
        let body = (object["response"] as? [String:Any]) ?? (object["message"] as? [String:Any]) ?? object
        if let model = body["model"] as? String { receipt.model = tariffs[model]?.model ?? LocalGatewayHeader.modelCategory(model) }
        if let tier = body["service_tier"] as? String, !["default","standard"].contains(tier) { standardTier = false }
        if receipt.provider == .openRouter, let node = object["provider"] as? String {
            // Persist only a provider identifier returned by the official OpenRouter endpoint.
            if node.range(of:#"^[A-Za-z0-9][A-Za-z0-9 ._-]{0,48}$"#,options:.regularExpression) != nil { receipt.node = node }
        }
        guard let usage = body["usage"] as? [String:Any] else { return }
        func number(_ value: Any?) -> Double? {
            guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
            return n.doubleValue
        }
        func count(_ value: Any?) -> Int? {
            guard let n = number(value), n <= 1e12, n.rounded() == n else { return nil }
            return Int(n)
        }
        let details = (usage["prompt_tokens_details"] ?? usage["input_tokens_details"]) as? [String:Any]
        let cached = count(details?["cached_tokens"] ?? usage["cache_read_input_tokens"] ?? usage["prompt_cache_hit_tokens"])
        let writes = count(usage["cache_creation_input_tokens"])
        if let cached { receipt.cacheRead = cached }
        if let writes { receipt.cacheWrite = writes }
        if let input = count(usage["input_tokens"] ?? usage["prompt_tokens"]) {
            receipt.input = receipt.provider == .anthropic ? input + (receipt.cacheRead ?? 0) + (receipt.cacheWrite ?? 0) : input
        }
        if let output = count(usage["output_tokens"] ?? usage["completion_tokens"]) { receipt.output = output }
        if receipt.provider == .openRouter, let cost = number(usage["cost"]) { receipt.reportedUSD = cost }
    }

    // Published standard text-token prices per million. Unknown snapshots, service tiers
    // and providers have no estimate. Tool fees and account-specific terms are excluded.
    private func estimate() -> Double? {
        guard receipt.provider == .openAI, let model = receipt.model,
              let input = receipt.input, let output = receipt.output,
              let cached = receipt.cacheRead, cached <= input else { return nil }
        let base = model.replacingOccurrences(of:#"-20\d{2}-\d{2}-\d{2}$"#,with:"",options:.regularExpression)
        guard model == base || model == base + (base == "gpt-5-mini" ? "-2025-08-07" : "-2025-04-14") else { return nil }
        let rates: (Double,Double,Double)
        switch base {
        case "gpt-4.1": rates = (2,0.5,8)
        case "gpt-4.1-mini": rates = (0.4,0.1,1.6)
        case "gpt-4.1-nano": rates = (0.1,0.025,0.4)
        case "gpt-5-mini": rates = (0.25,0.025,2)
        default: return nil
        }
        return (Double(input-cached)*rates.0 + Double(cached)*rates.1 + Double(output)*rates.2) / 1_000_000
    }
}
