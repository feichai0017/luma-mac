import Foundation

enum CPAUsageQueue {
    /// Only this Luma-managed service enables a private management key. Its v8 queue
    /// is consumptive. Never drain an independently managed CPA instance.
    static func read(_ service: CPAManagedService) async throws -> [GatewayReceipt] {
        guard service.process.isRunning else { return [] }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,"ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        config.timeoutIntervalForRequest = 5; config.timeoutIntervalForResource = 10
        let session = URLSession(configuration:config,delegate:CPANoRedirect(),delegateQueue:nil)
        defer { session.invalidateAndCancel() }
        let url = URL(string:"http://127.0.0.1:\(service.api.port)/v8/management/observability/usage/queue?count=16")!
        var request = URLRequest(url:url)
        request.setValue("Bearer " + service.managementKey,forHTTPHeaderField:"Authorization")
        let (stream,response) = try await session.bytes(for:request)
        guard let http = response as? HTTPURLResponse, http.url == url, http.statusCode == 200, http.expectedContentLength <= 8 << 20 else {
            throw GatewayPoolError("CPA 用量队列暂不可用。")
        }
        var data = Data()
        for try await b in stream {
            guard data.count < 8 << 20 else { throw GatewayPoolError("CPA 用量批次超出大小限制。") }
            data.append(b)
        }
        return try decode(data)
    }

    static func decode(_ data: Data, tariffs: [GatewayTariff] = GatewayTariffBook.shared.snapshot()) throws -> [GatewayReceipt] {
        // Decode just accounting fields. CPA also exposes auth files, API keys, IP
        // addresses and response headers in these objects; never retain those keys.
        struct Record: Decodable {
            struct Bucket: Decodable { var total_tokens: Int?; var cache_read_tokens: Int?; var cache_write_tokens: Int? }
            struct Breakdown: Decodable { var input: Bucket?; var output: Bucket?; var quality: String? }
            struct Failure: Decodable { var status_code: Int? }
            struct Cost: Decodable { var cost: Double?; var cost_in_usd_ticks: Int64? }
            let timestamp: String?
            let model: String?
            let provider: String?
            let endpoint: String?
            let response_model: String?
            let effective_service_tier: String?
            let response_service_tier: String?
            let auth_index: String?
            let latency_ms: Int?
            let token_breakdown: Breakdown?
            let cost_details: Cost?
            let fail: Failure?
        }
        let pricing = Dictionary(tariffs.filter { $0.provider == nil }.map { ($0.model,$0) },uniquingKeysWith:{ _,last in last })
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime,.withFractionalSeconds]
        let fallback = ISO8601DateFormatter()
        return try JSONDecoder().decode([Record].self,from:data).compactMap { record in
            guard let time = record.timestamp, let started = format.date(from:time) ?? fallback.date(from:time) else { return nil }
            let path = record.endpoint?.split(separator:" ").last.map(String.init) ?? ""
            var receipt = GatewayReceipt(identity:nil,provider:nil,track:GatewayTrack(path:path),requested:record.model.map(LocalGatewayHeader.modelCategory) ?? "其他模型")
            receipt.started = started; receipt.fromCPA = true
            receipt.model = record.response_model.map { pricing[$0]?.model ?? LocalGatewayHeader.modelCategory($0) }
            if let provider = record.provider, provider.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9_-]{0,36}$"#,options:.regularExpression) != nil {
                receipt.node = provider
            }
            if let index = record.auth_index, index.range(of:#"^[a-f0-9]{16}$"#,options:.regularExpression) != nil { receipt.cpaAccount = index }
            receipt.status = record.fail?.status_code ?? 0
            receipt.duration = Double(max(0,record.latency_ms ?? 0))/1000
            if let b = record.token_breakdown, b.quality == "complete" {
                receipt.input = b.input?.total_tokens; receipt.output = b.output?.total_tokens
                receipt.cacheRead = b.input?.cache_read_tokens; receipt.cacheWrite = b.input?.cache_write_tokens
            }
            if let ticks = record.cost_details?.cost_in_usd_ticks, ticks >= 0 { receipt.reportedUSD = Double(ticks)/1e10 }
            else if record.provider?.lowercased() == "openrouter", let amount = record.cost_details?.cost, amount >= 0, amount.isFinite {
                receipt.reportedUSD = amount
            }
            let tier = record.response_service_tier ?? record.effective_service_tier
            if receipt.status == 200, tier.map({ ["default","standard"].contains($0) }) ?? true,
               let rate = receipt.model.flatMap({ pricing[$0] }) {
                receipt.customTariff = rate; receipt.estimatedUSD = rate.estimate(receipt)
            }
            return receipt
        }
    }
}
