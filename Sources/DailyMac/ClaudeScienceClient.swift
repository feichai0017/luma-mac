import Foundation

/// A connection exists only while the workspace is open. Session files contain no request headers.
struct ClaudeScienceClient {
    enum Effort: String, Codable, CaseIterable {
        case standard, low, medium, high
        var label: String {
            switch self {
            case .standard: return "模型默认"
            case .low: return "低"
            case .medium: return "中"
            case .high: return "高"
            }
        }
    }
    enum Issue: LocalizedError {
        case route, credential, input, size, reply, unavailable, status(Int), file
        var errorDescription: String? {
            switch self {
            case .route: return "请使用 HTTPS 服务地址或本机回环 HTTP 地址，填到 API 前缀（如 /v1）。"
            case .credential: return "请填写目标服务的 API Key。"
            case .input: return "请检查模型 ID 和问题内容。"
            case .size: return "请求或回复过大，可关闭附带上文或缩短材料。"
            case .reply: return "没有收到完整、可识别的文本回复。请检查模型与协议。"
            case .unavailable: return "无法连接网关，请检查地址和服务状态。"
            case .status(401), .status(403): return "当前网关拒绝了访问，请检查授权。"
            case .status(300..<400): return "已阻止网关重定向。"
            case .status(let code): return "网关返回 HTTP \(code)。请核对模型和推理强度是否受支持。"
            case .file: return "文件格式、大小或权限不符合要求，当前会话已保留。"
            }
        }
    }

    let base: URL
    let track: GatewayTrack
    let key: String
    let bearer: Bool

    init(base: String, track: GatewayTrack, key: String, bearer: Bool) throws {
        let endpoint = GatewayCustomEndpoint(base: base, tracks: [track], bearerForMessages: bearer)
        do { try endpoint.validate() } catch { throw Issue.route }
        guard var components = URLComponents(string: base),
              !["/messages", "/chat/completions", "/responses", "/models"].contains(where: { components.path.hasSuffix($0) })
        else { throw Issue.route }
        if components.path.isEmpty || components.path == "/" { components.path = "/v1" }
        guard let url = components.url else { throw Issue.route }
        guard !key.isEmpty || (url.scheme == "http" && url.host == "127.0.0.1"),
              key.utf8.count <= 4096, key.utf8.allSatisfy({ (33...126).contains($0) }) else { throw Issue.credential }
        self.base = url
        self.track = track
        self.key = key
        self.bearer = bearer || track != .messages
    }

    var address: String { base.absoluteString }
    var origin: String { base.host.map { $0 + (base.port.map { ":" + String($0) } ?? "") } ?? "" }

    private func request(path: String) -> URLRequest {
        let url = base.appendingPathComponent(path)
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 90)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !key.isEmpty {
            request.setValue(bearer ? "Bearer " + key : key, forHTTPHeaderField: bearer ? "Authorization" : "x-api-key")
        }
        if track == .messages { request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        return request
    }

    func models() async throws -> [String] {
        let data = try await perform(request(path: "models"))
        struct Listing: Decodable {
            struct Model: Decodable { let id: String }
            let data: [Model]
        }
        guard let rows = try? JSONDecoder().decode(Listing.self, from: data).data, rows.count <= 5000 else { throw Issue.reply }
        let ids = Set(rows.map(\.id).filter(CPALocalAPI.validModel))
        guard !ids.isEmpty else { throw Issue.reply }
        return ids.sorted()
    }

    func message(model: String, effort: Effort, question: String, history: [ClaudeScienceTurn]) async throws -> ClaudeScienceTurn {
        guard CPALocalAPI.validModel(model), !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue.input }
        guard question.utf8.count <= 131_072, history.count <= 32 else { throw Issue.size }
        var messages = [[String: String]]()
        for turn in history {
            messages.append(["role": "user", "content": turn.question])
            messages.append(["role": "assistant", "content": turn.answer])
        }
        messages.append(["role": "user", "content": question])
        var payload: [String: Any] = ["model": model, "stream": false]
        switch track {
        case .messages:
            payload["messages"] = messages
            payload["max_tokens"] = 4096
            if effort != .standard { payload["output_config"] = ["effort": effort.rawValue] }
        case .chat:
            payload["messages"] = messages
            payload["max_completion_tokens"] = 4096
            if effort != .standard { payload["reasoning_effort"] = effort.rawValue }
        case .responses:
            payload["input"] = messages
            payload["max_output_tokens"] = 4096
            payload["store"] = false
            if effort != .standard { payload["reasoning"] = ["effort": effort.rawValue] }
        }
        let body = try JSONSerialization.data(withJSONObject: payload)
        guard body.count <= 524_288 else { throw Issue.size }
        var request = request(path: String(track.path.dropFirst(4)))
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let data = try await perform(request)
        typealias Object = [String: Any]
        guard let result = try? JSONSerialization.jsonObject(with: data) as? Object, result["error"] is NSNull || result["error"] == nil
        else { throw Issue.reply }
        var text = ""
        var incomplete = false
        switch track {
        case .messages:
            guard let blocks = result["content"] as? [Object] else { throw Issue.reply }
            text = blocks.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            incomplete = result["stop_reason"] as? String == "max_tokens"
        case .chat:
            guard let choice = (result["choices"] as? [Object])?.first,
                  let message = choice["message"] as? Object, let content = message["content"] as? String else { throw Issue.reply }
            text = content
            incomplete = choice["finish_reason"] as? String == "length"
        case .responses:
            let output = result["output"] as? [Object] ?? []
            let blocks = output.filter { $0["type"] as? String == "message" }.flatMap { $0["content"] as? [Object] ?? [] }
            text = blocks.filter { $0["type"] as? String == "output_text" }.compactMap { $0["text"] as? String }.joined(separator: "\n")
            incomplete = result["status"] as? String == "incomplete"
        }
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Issue.reply }
        let returned = (result["model"] as? String).flatMap { CPALocalAPI.validModel($0) ? $0 : nil }
        return ClaudeScienceTurn(question: question, answer: text, model: returned ?? model, origin: origin,
                                 track: track, effort: effort, incomplete: incomplete)
    }

    private func perform(_ request: URLRequest) async throws -> Data {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        if ["127.0.0.1", "::1", "[::1]"].contains(base.host) {
            config.connectionProxyDictionary = ["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,"ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        }
        let session = URLSession(configuration: config, delegate: CPANoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse, http.url == request.url else { throw Issue.reply }
            guard http.statusCode == 200 else { throw Issue.status(http.statusCode) }
            let limit = 2_097_152
            guard http.expectedContentLength <= limit else { throw Issue.size }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw Issue.size }
                data.append(byte)
            }
            return data
        } catch let error as Issue { throw error }
        catch { throw Issue.unavailable }
    }
}
