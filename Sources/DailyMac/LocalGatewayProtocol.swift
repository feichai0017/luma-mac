import Foundation
import Security

enum LocalGatewayProvider: String, CaseIterable, Identifiable, Codable {
    case openAI = "OpenAI"
    case anthropic = "Anthropic"
    case deepseek = "DeepSeek"
    case ollama = "Ollama"
    case openRouter = "OpenRouter"
    case custom = "自定义 API"
    var id: Self { self }

    var paths: [String] {
        switch self {
        case .custom: return ["/v1/responses", "/v1/messages", "/v1/messages/count_tokens", "/v1/chat/completions"]
        case .openAI: return ["/v1/responses", "/v1/chat/completions"]
        case .anthropic: return ["/v1/messages", "/v1/messages/count_tokens"]
        case .deepseek, .ollama, .openRouter: return ["/v1/chat/completions"]
        }
    }

    var host: String {
        switch self {
        case .custom: return ""
        case .openAI: return "api.openai.com"
        case .anthropic: return "api.anthropic.com"
        case .deepseek: return "api.deepseek.com"
        case .ollama: return "127.0.0.1:11434"
        case .openRouter: return "openrouter.ai"
        }
    }
}

struct GatewayCustomEndpoint: Codable, Equatable {
    var base: String
    var tracks: Set<GatewayTrack>
    var bearerForMessages: Bool?

    func validate() throws {
        guard !tracks.isEmpty, base.utf8.count <= 2048, let parts = URLComponents(string: base),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, parts.port.map({ (1...65535).contains($0) }) ?? true,
              !base.contains("\\"), !base.contains("%"), !base.contains(where: { $0.isWhitespace }),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              parts.scheme == "https" || (parts.scheme == "http" && ["127.0.0.1", "[::1]", "::1"].contains(host)) else {
            throw GatewayPoolError("请使用 HTTPS API 基址或本机回环 HTTP 地址，并选择上游支持的协议。")
        }
    }
    func url(path: String, beta: Bool) throws -> URL {
        try validate()
        guard let track = GatewayTrack(path: path), tracks.contains(track),
              var parts = URLComponents(string: base) else { throw LocalGatewayError(503) }
        // The supplied base already includes the API prefix (for example /v1).
        let stem = parts.path.hasSuffix("/") ? String(parts.path.dropLast()) : parts.path
        parts.path = stem + String(path.dropFirst(3))
        if beta { parts.queryItems = [URLQueryItem(name: "beta", value: "true")] }
        guard let url = parts.url else { throw LocalGatewayError(400) }
        return url
    }
}

struct LocalGatewayError: Error {
    let status: Int
    init(_ status: Int) { self.status = status }
    var message: String {
        switch status {
        case 400: return "Malformed request"
        case 401: return "Invalid local authentication"
        case 403: return "Forbidden origin or host"
        case 404: return "Unsupported route"
        case 405: return "Method not allowed"
        case 408: return "Request timed out"
        case 411: return "Content-Length required"
        case 413: return "Request is too large"
        case 415: return "Expected application/json"
        case 429: return "Too many local requests"
        case 431: return "Headers are too large"
        case 499: return "Request cancelled"
        case 503: return "No account assigned to this protocol"
        case 504: return "Upstream timed out"
        default: return "Upstream unavailable"
        }
    }
}

struct LocalGatewayHeader {
    let length: Int
    let path: String
    let beta: String?
    let betaQuery: Bool
    static let headerCap = 16 * 1024
    static let bodyCap = 4 * 1024 * 1024
    static let separator = Data("\r\n\r\n".utf8)

    static func parse(_ header: Data, provider: LocalGatewayProvider? = nil, port: UInt16, localKey: String) throws -> Self {
        guard header.count <= headerCap else { throw LocalGatewayError(431) }
        guard let wire = String(data: header, encoding: .ascii) else { throw LocalGatewayError(400) }
        let lines = wire.components(separatedBy: "\r\n")
        guard let first = lines.first else { throw LocalGatewayError(400) }
        let request = first.components(separatedBy: " ")
        guard request.count == 3, request[2] == "HTTP/1.1" else { throw LocalGatewayError(400) }
        guard request[0] == "POST" else { throw LocalGatewayError(405) }
        var headers: [String:String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { throw LocalGatewayError(400) }
            let field = line[..<colon].lowercased()
            guard field.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }),
                  headers[field] == nil else { throw LocalGatewayError(400) }
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard value.utf8.allSatisfy({ (32...126).contains($0) }) else { throw LocalGatewayError(400) }
            headers[field] = value
        }
        guard headers["host"] == "127.0.0.1:\(port)", headers["origin"] == nil,
              headers["sec-fetch-site"] == nil else { throw LocalGatewayError(403) }
        let target = request[1]
        let path = target.hasSuffix("?beta=true") ? String(target.dropLast("?beta=true".count)) : target
        let messages = path == "/v1/messages" || path == "/v1/messages/count_tokens"
        let bearer = headers["authorization"]
        let apiKey = headers["x-api-key"]
        let allowed = (apiKey == nil && constantMatch(bearer ?? "", "Bearer " + localKey))
            || (messages && bearer == nil && constantMatch(apiKey ?? "", localKey))
        guard allowed else { throw LocalGatewayError(401) }
        guard path == target || messages,
              (provider.map { $0.paths.contains(path) } ?? LocalGatewayProvider.allCases.contains { $0.paths.contains(path) }) else { throw LocalGatewayError(404) }
        let beta = messages ? headers["anthropic-beta"] : nil
        if let beta, beta.utf8.count > 1024 || !beta.utf8.allSatisfy({ byte in
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || [32, 44, 45, 95].contains(byte)
        }) { throw LocalGatewayError(400) }
        guard headers["transfer-encoding"] == nil, headers["expect"] == nil, headers["content-encoding"] == nil else { throw LocalGatewayError(400) }
        guard let field = headers["content-length"], !field.isEmpty, field.utf8.allSatisfy({ (48...57).contains($0) }) else { throw LocalGatewayError(411) }
        guard let length = Int(field), length <= bodyCap else { throw LocalGatewayError(413) }
        guard length > 0 else { throw LocalGatewayError(400) }
        guard headers["content-type"]?.components(separatedBy: ";").first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json" else { throw LocalGatewayError(415) }
        return .init(length: length, path: path, beta: beta, betaQuery:path != target)
    }

    private static func constantMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8), b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var difference: UInt8 = 0
        for i in a.indices { difference |= a[i] ^ b[i] }
        return difference == 0
    }

    func upstream(provider: LocalGatewayProvider, key: String, body: Data, modelOverride: String? = nil, streamUsage: Bool = false, custom: GatewayCustomEndpoint? = nil) throws -> URLRequest {
        guard provider.paths.contains(path), body.count == length else { throw LocalGatewayError(400) }
        let remotePath: String
        switch provider {
        case .deepseek: remotePath = "/chat/completions"
        case .openRouter: remotePath = "/api" + path
        default: remotePath = path
        }
        let url: URL
        if provider == .custom {
            guard let custom else { throw LocalGatewayError(503) }
            url = try custom.url(path: path, beta: betaQuery)
        } else {
            url = URL(string: (provider == .ollama ? "http://" : "https://") + provider.host + remotePath + (betaQuery ? "?beta=true" : ""))!
        }
        var request = URLRequest(url: url, timeoutInterval: 180)
        request.httpMethod = "POST"
        if let modelOverride {
            guard var object = (try? JSONSerialization.jsonObject(with: body)) as? [String:Any], object["model"] is String else { throw LocalGatewayError(400) }
            object["model"] = modelOverride
            request.httpBody = try JSONSerialization.data(withJSONObject:object, options:.withoutEscapingSlashes)
        } else { request.httpBody = body }
        if streamUsage, path == "/v1/chat/completions", provider != .ollama,
           var object = (try? JSONSerialization.jsonObject(with:request.httpBody ?? body)) as? [String:Any],
           object["stream"] as? Bool == true, object["stream_options"] == nil || object["stream_options"] is [String:Any] {
            var options = object["stream_options"] as? [String:Any] ?? [:]
            if options["include_usage"] == nil {
                options["include_usage"] = true; object["stream_options"] = options
                request.httpBody = try JSONSerialization.data(withJSONObject:object,options:.withoutEscapingSlashes)
            }
        }
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if provider == .anthropic || (provider == .custom && GatewayTrack(path: path) == .messages) {
            if provider == .custom && custom?.bearerForMessages == true {
                request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            } else { request.setValue(key, forHTTPHeaderField: "x-api-key") }
            if let beta { request.setValue(beta, forHTTPHeaderField: "anthropic-beta") }
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else if provider != .ollama { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
        return request
    }

    // Only known public IDs are ever shown. A custom model identifier can include private
    // project names or pasted credentials, so group every unrecognized value together.
    private static let modelIDs: Set<String> = [
        "gpt-4o", "gpt-4o-mini", "gpt-4.1", "gpt-4.1-mini", "gpt-4.1-nano",
        "gpt-5", "gpt-5-mini", "gpt-5-nano", "gpt-5.1", "gpt-5.2", "gpt-5.3-codex", "gpt-5.4",
        "o1", "o3", "o3-mini", "o4-mini", "claude-sonnet-4-5", "claude-opus-4-5", "claude-haiku-4-5",
        "claude-sonnet-4-6", "claude-opus-4-6", "deepseek-chat", "deepseek-reasoner",
        "deepseek-v4-flash", "deepseek-v4-pro", "llama3.2", "llama3.1", "qwen3", "gemma3", "deepseek-r1"
    ]
    static func modelCategory(in body: Data) -> String {
        struct Selection: Decodable { let model: String }
        guard let value = try? JSONDecoder().decode(Selection.self, from: body).model,
              !value.isEmpty else { return "其他模型" }
        return modelCategory(value)
    }

    static func modelCategory(_ value: String) -> String {
        guard value.utf8.count <= 100 else { return "其他模型" }
        let parts = value.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count == 1 || (parts.count == 2 && ["openai","anthropic","deepseek","meta-llama","google","qwen"].contains(String(parts[0]))) else { return "其他模型" }
        let name = String(parts.last ?? "")
        let base = name.replacingOccurrences(of:#"-20\d{2}(-\d{2}-\d{2}|\d{4})$"#,with:"",options:.regularExpression)
        return modelIDs.contains(base) ? value : "其他模型"
    }

    static func localKey() throws -> String {
        var random = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, random.count, &random)
        guard status == errSecSuccess else { throw LocalGatewayError(500) }
        return "luma-" + random.map { String(format: "%02x", $0) }.joined()
    }

    static func acceptsKey(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 8192 && text.utf8.allSatisfy { (33...126).contains($0) }
    }
}
