import Foundation

enum LiteLLMUpstream: String, CaseIterable, Identifiable {
    case openai, anthropic, deepseek, ollama
    var id: Self { self }
    var name: String {
        switch self { case .openai: return "OpenAI 兼容"; case .anthropic: return "Anthropic"; case .deepseek: return "DeepSeek"; case .ollama: return "Ollama" }
    }
    var endpoint: String {
        switch self {
        case .openai: return "https://api.openai.com/v1"
        case .anthropic: return "https://api.anthropic.com"
        case .deepseek: return "https://api.deepseek.com"
        case .ollama: return "http://127.0.0.1:11434"
        }
    }
    var provider: String { self == .ollama ? "ollama_chat" : rawValue }
    var defaultKey: String? {
        switch self { case .openai: return "OPENAI_API_KEY"; case .anthropic: return "ANTHROPIC_API_KEY"; case .deepseek: return "DEEPSEEK_API_KEY"; case .ollama: return nil }
    }
}

struct LiteLLMProfile {
    struct Invalid: LocalizedError { let reason: String; var errorDescription: String? { reason } }
    static let clientKey = "LUMA_LITELLM_CLIENT_KEY"
    static let customKey = "LUMA_LITELLM_UPSTREAM_KEY"
    let upstream: LiteLLMUpstream
    let alias: String
    let model: String
    let endpoint: String
    let key: String?
    let port: Int

    init(upstream: LiteLLMUpstream, alias: String, model: String, endpoint: String, port: String) throws {
        func valid(_ value: String, _ pattern: String) -> Bool {
            value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
        }
        guard valid(alias, "^[A-Za-z0-9][A-Za-z0-9._-]{0,95}$"),
              valid(model, "^[A-Za-z0-9][A-Za-z0-9._:/-]{0,159}$"),
              !model.contains(".."), !model.contains("//"), !model.hasSuffix("/") else {
            throw Invalid(reason: "填写模型别名与上游模型 ID。使用英文字母、数字及常用模型分隔符。")
        }
        guard valid(port, "^[0-9]{1,5}$"), let number = Int(port), (1024...65535).contains(number) else {
            throw Invalid(reason: "本机端口应在 1024 至 65535 之间。")
        }
        guard endpoint.utf8.count <= 512, !endpoint.contains("%"), !endpoint.contains("\\"),
              valid(endpoint, "^[A-Za-z0-9:/._\\[\\]-]+$"),
              let url = URLComponents(string: endpoint), let host = url.host?.lowercased(),
              let scheme = url.scheme, ["https", "http"].contains(scheme),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true,
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw Invalid(reason: "请输入完整 HTTPS 上游地址，或使用回环地址连接本地服务。")
        }
        let isLoopback = ["127.0.0.1", "[::1]", "::1", "localhost"].contains(host)
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard isLoopback || (!labels.isEmpty && labels.allSatisfy { valid(String($0), "^[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?$") }),
              scheme == "https" || isLoopback else { throw Invalid(reason: "远端上游必须使用 HTTPS。") }
        // Ollama's native API usually has no authentication. Only connect it
        // on loopback; an authenticated remote gateway can use OpenAI mode.
        guard upstream != .ollama || isLoopback else { throw Invalid(reason: "Ollama 原生端点需要使用本机回环地址。") }
        guard !isLoopback || (url.port ?? (scheme == "https" ? 443 : 80)) != number else {
            throw Invalid(reason: "上游地址与代理监听端口相同，会形成转发循环。")
        }
        self.upstream = upstream
        self.alias = alias
        self.model = model
        self.endpoint = endpoint.hasSuffix("/") ? String(endpoint.dropLast()) : endpoint
        self.port = number
        let official = URLComponents(string: upstream.endpoint)
        let isOfficial = scheme == "https" && host == official?.host && (url.port ?? 443) == 443
        key = upstream == .ollama ? nil : isOfficial ? upstream.defaultKey : Self.customKey
    }

    var yaml: String {
        var lines = ["# Start with: litellm --config <this-file> --host 127.0.0.1 --port \(port)",
                     "model_list:", "  - model_name: \"\(alias)\"", "    litellm_params:",
                     "      model: \"\(upstream.provider)/\(model)\"", "      api_base: \"\(endpoint)\""]
        if let key { lines.append("      api_key: \"os.environ/\(key)\"") }
        if upstream == .openai {
            // OpenAI-compatible deployments often implement Chat Completions
            // alone. Pin this documented Messages adapter to that protocol.
            lines += ["litellm_settings:", "  use_chat_completions_url_for_anthropic_messages: true"]
        }
        lines += ["general_settings:", "  master_key: \"os.environ/\(Self.clientKey)\""]
        return lines.joined(separator: "\n") + "\n"
    }

    func save(to file: URL) throws {
        try Data(yaml.utf8).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    static func installed(_ url: URL) -> Bool {
        guard url.isFileURL, url.lastPathComponent == "litellm", !url.path.contains("\n"), !url.path.contains("\r") else { return false }
        var directory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &directory) && !directory.boolValue && FileManager.default.isExecutableFile(atPath: url.path)
    }

    static func findInstalled() -> URL? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [home.appendingPathComponent(".local/bin/litellm"), URL(fileURLWithPath: "/opt/homebrew/bin/litellm"),
                URL(fileURLWithPath: "/usr/local/bin/litellm")].first { installed($0) }
    }

    func launchCommand(executable: URL, config: URL) -> String {
        let quote = SessionTerminal.shellQuoted
        let require = ([Self.clientKey] + (key.map { [$0] } ?? [])).map { ": \"\u{24}{\($0):?请先在终端环境设置 \($0)}\"" }
        let arguments = [executable.path, "--config", config.path, "--host", "127.0.0.1", "--port", String(port)]
        let call = arguments.map(quote).joined(separator: " ")
        return "/bin/sh -c " + quote((require + ["exec " + call]).joined(separator: " && "))
    }
}
