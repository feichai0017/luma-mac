import Foundation
import CryptoKit

struct OllamaSetupError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

private final class OllamaNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct OllamaLocalTag: Decodable, Identifiable, Hashable {
    let name: String
    let digest: String
    let size: Int64
    let remote_model: String?
    let remote_host: String?
    var id: String { name }

    static func localName(_ name: String) -> Bool {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-/:")
        return !name.isEmpty && name.utf8.count <= 200 && !name.hasPrefix("-") && !name.hasPrefix("/") &&
            !name.contains("..") && name.unicodeScalars.allSatisfy(allowed.contains) &&
            !(name.lowercased().hasSuffix(":cloud") || name.lowercased().hasSuffix("-cloud"))
    }
    var localCandidate: Bool {
        Self.localName(name) && (remote_model ?? "").isEmpty && (remote_host ?? "").isEmpty && !digest.isEmpty && size >= 0
    }
}

struct LocalOllamaClient {
    let endpoint: URL

    init(host: String? = ProcessInfo.processInfo.environment["OLLAMA_HOST"], numericLoopback: Bool = false) throws {
        var raw = (host ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.isEmpty { raw = "127.0.0.1:11434" }
        let explicitScheme = raw.contains("://")
        if !explicitScheme { raw = "http://" + raw }
        guard var parts = URLComponents(string: raw), ["http","https"].contains(parts.scheme),
              let host = parts.host?.lowercased(), parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil, ["","/"].contains(parts.path),
              ["127.0.0.1","localhost","[::1]","::1","0.0.0.0","[::]"].contains(host),
              parts.port.map({ (1...65535).contains($0) }) ?? true else {
            throw OllamaSetupError("OLLAMA_HOST 未指向可识别的本机回环地址。")
        }
        if host == "0.0.0.0" || (numericLoopback && host == "localhost") { parts.host = "127.0.0.1" }
        if host == "[::]" { parts.host = "[::1]" }
        if !explicitScheme && parts.port == nil { parts.port = 11434 }
        parts.path = ""
        guard let url = parts.url else { throw OllamaSetupError("Ollama 地址无效。") }
        endpoint = url
    }

    func request<T: Decodable>(_ path: String, json: Data? = nil, limit: Int = 4 * 1024 * 1024,
                               requestTimeout: TimeInterval = 4, resourceTimeout: TimeInterval = 8, as: T.Type) async throws -> T {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.urlCredentialStorage = nil
        config.connectionProxyDictionary = ["HTTPEnable": false, "HTTPSEnable": false, "SOCKSEnable": false]
        config.timeoutIntervalForRequest = requestTimeout; config.timeoutIntervalForResource = resourceTimeout
        let session = URLSession(configuration: config, delegate: OllamaNoRedirect(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var req = URLRequest(url: endpoint.appendingPathComponent(path))
        if let json {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = json
        }
        let (bytes, response) = try await session.bytes(for: req)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == req.url,
              http.expectedContentLength <= limit else { throw OllamaSetupError("Ollama 没有返回可读取的模型信息。") }
        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { throw OllamaSetupError("Ollama 的模型信息超过读取上限。") }
            data.append(byte)
        }
        return try JSONDecoder().decode(T.self, from: data)
    }

    func tags() async throws -> [OllamaLocalTag] {
        struct Tags: Decodable { let models: [OllamaLocalTag] }
        let tags = try await request("api/tags", as: Tags.self).models
        var seen = Set<String>()
        return tags.filter { $0.localCandidate && seen.insert($0.name).inserted }.sorted { $0.name < $1.name }
    }

    func verify(_ tag: OllamaLocalTag, for client: LocalModelClient? = nil) async throws {
        struct Metadata: Decodable { let remote_model: String?; let remote_host: String?; let capabilities: [String]? }
        guard tag.localCandidate, try await tags().contains(where: { $0.name == tag.name && $0.digest == tag.digest }) else {
            throw OllamaSetupError("所选模型已经变化，请刷新后重新选择。")
        }
        let info = try await request("api/show", json: try JSONEncoder().encode(["model": tag.name]), as: Metadata.self)
        guard (info.remote_model ?? "").isEmpty && (info.remote_host ?? "").isEmpty else {
            throw OllamaSetupError("这是云端模型，请选择本地权重。")
        }
        if let capabilities = info.capabilities {
            guard capabilities.contains("completion") else { throw OllamaSetupError("该模型不提供文本生成。") }
            if client == .openCode && !capabilities.contains("tools") {
                throw OllamaSetupError("OpenCode 需要可调用工具的模型。请换一个模型，或使用 Aider。")
            }
        }
    }
}

enum LocalModelClient: String, CaseIterable, Identifiable {
    case openCode = "OpenCode", aider = "Aider"
    var id: Self { self }
    func executable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        if self == .openCode { return try? DefaultClientSwitch(home: home).executable(.opencode) }
        return [home.appendingPathComponent(".local/bin/aider"), URL(fileURLWithPath:"/opt/homebrew/bin/aider"),
                URL(fileURLWithPath:"/usr/local/bin/aider")].first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }
}

/// A history database belongs to one model at one local endpoint. The receipt contains no credentials.
struct LocalOpenCodeProfile: Codable, Equatable {
    let endpoint: String
    let model: String
    let major: Int

    static func root(_ home: URL) -> URL {
        home.resolvingSymlinksInPath().appendingPathComponent("Library/Application Support/Luma/LocalOpenCode")
    }
    func directory(_ home: URL) -> URL {
        let identity = "\(major)\n\(endpoint)\n\(model)"
        let key = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        return Self.root(home).appendingPathComponent(key)
    }
    func save(home: URL) throws {
        let files = DefaultClientSwitch(home: home)
        try files.privateDirectory(Self.root(home))
        let folder = directory(home)
        try files.privateDirectory(folder)
        let file = folder.appendingPathComponent("model.json")
        if try files.contents(file, limit: 4096) == nil {
            do { try files.replace(file, expected: nil, with: JSONEncoder().encode(self)) }
            catch DefaultClientFailure.changed {} // A second launch can create the same immutable receipt.
        }
        guard try Self.load(folder: folder, home: home) == self else { throw DefaultClientFailure.changed }
    }
    static func load(folder: URL, home: URL) throws -> Self {
        guard folder.deletingLastPathComponent().standardizedFileURL.path == root(home).standardizedFileURL.path,
              folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path,
              let data = try DefaultClientSwitch(home: home).contents(folder.appendingPathComponent("model.json"), limit: 4096) else {
            throw DefaultClientFailure.unsafe
        }
        let profile = try JSONDecoder().decode(Self.self, from: data)
        guard profile.directory(home).standardizedFileURL.path == folder.standardizedFileURL.path else { throw DefaultClientFailure.changed }
        return profile
    }
    static func dataHomes(_ home: URL) -> [URL] {
        guard let folders = try? FileManager.default.contentsOfDirectory(at: root(home), includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        return folders.compactMap { folder in
            guard folder.lastPathComponent.utf8.count == 64, let profile = try? load(folder: folder, home: home) else { return nil }
            return profile.directory(home).appendingPathComponent("data")
        }
    }

    static func installedMajor(binary: URL, home: URL) throws -> Int {
        let output = try DefaultClientSwitch.inspect(binary, ["--version"], env: [
            "HOME": home.path, "PATH": binary.deletingLastPathComponent().path + ":/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        ], cwd: FileManager.default.temporaryDirectory, seconds: 5)
        let version = String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard let major = OpenCodeVersion.major(version), major == 1 || major == 2 else {
            throw OllamaSetupError("当前支持 OpenCode 1.x 和 2.x。")
        }
        return major
    }
    func restoredLaunch(binary: URL, home: URL) throws -> LocalModelLaunch {
        guard try Self.installedMajor(binary: binary, home: home) == major else {
            throw OllamaSetupError("该会话由 OpenCode " + String(major) + ".x 创建，请使用相同主版本恢复。")
        }
        return try LocalModelLaunch(client: .openCode, binary: binary, major: major, modelName: model,
                                    server: LocalOllamaClient(host: endpoint), home: home)
    }
}

struct LocalModelLaunch {
    let binary: URL
    let arguments: [String]
    let environment: [String:String]
    let profile: LocalOpenCodeProfile?

    init(client: LocalModelClient, binary: URL, major: Int, modelName: String, server: LocalOllamaClient, home: URL) throws {
        guard OllamaLocalTag.localName(modelName) else { throw OllamaSetupError("无效的本地模型。") }
        self.binary = binary
        let base = server.endpoint.absoluteString
        var env = [
            "HOME": home.path, "PATH": [binary.deletingLastPathComponent().path, "/opt/homebrew/bin","/usr/local/bin","/usr/bin","/bin","/usr/sbin","/sbin"].joined(separator: ":"),
            "LANG": "en_US.UTF-8", "TERM": "xterm-256color", "NO_PROXY": "127.0.0.1,localhost,::1"
        ]
        switch client {
        case .aider:
            profile = nil
            let model = "ollama_chat/" + modelName
            // Aider requires a YAML mapping when an explicit config file is supplied.
            // Pin this launch's options separately from project and user config.
            let files = DefaultClientSwitch(home: home)
            let configDirectory = home.appendingPathComponent("Library/Application Support/Luma/LocalAider")
            try files.privateDirectory(configDirectory)
            let config = configDirectory.appendingPathComponent("empty-v1.yml")
            let emptyMapping = Data("{}\n".utf8)
            if try files.contents(config, limit: 64) == nil {
                do { try files.replace(config, expected: nil, with: emptyMapping) }
                catch DefaultClientFailure.changed { /* A concurrent launch may have published the same file. */ }
            }
            guard try files.contents(config, limit: 64) == emptyMapping else { throw DefaultClientFailure.changed }
            arguments = ["--config",config.path,"--env-file","/dev/null","--set-env","OLLAMA_API_BASE=" + base,
                         "--api-key","ollama=ollama","--model",model,"--weak-model",model,"--editor-model",model]
            env["PYTHON_DOTENV_DISABLED"] = "1"
            env["OLLAMA_API_BASE"] = base
        case .openCode:
            guard major == 1 || major == 2 else {
                throw OllamaSetupError("当前支持 OpenCode 1.x 和 2.x。")
            }
            let provider = "luma-ollama", model = provider + "/" + modelName
            let models = [modelName: ["name": modelName]]
            let options = ["baseURL": base + "/v1", "apiKey":"ollama"]
            let config: [String: Any]
            if major == 1 {
                config = ["model":model, "small_model":model, "enabled_providers":[provider],
                          "provider":[provider:["npm":"@ai-sdk/openai-compatible","name":"Ollama","options":options,"models":models]]]
                arguments = ["--model",model]
            } else {
                config = ["model":model,"providers":[provider:["package":"@opencode/ai/providers/openai-compatible",
                                                               "name":"Ollama","settings":options,"models":models]]]
                arguments = ["--standalone"]
            }
            env["OPENCODE_CONFIG_CONTENT"] = String(decoding: try JSONSerialization.data(withJSONObject: config, options:[.sortedKeys,.withoutEscapingSlashes]), as: UTF8.self)
            env["OPENCODE_DISABLE_MODELS_FETCH"] = "1"
            env["OPENCODE_DISABLE_PROJECT_CONFIG"] = "1"
            let saved = LocalOpenCodeProfile(endpoint: base, model: modelName, major: major)
            profile = saved
            let root = saved.directory(home)
            for (key,name) in [("XDG_CONFIG_HOME","config"),("XDG_DATA_HOME","data"),("XDG_STATE_HOME","state"),("XDG_CACHE_HOME","cache")] {
                env[key] = root.appendingPathComponent(name).path
            }
        }
        self.environment = env
    }

    func invocation(extraArguments: [String] = []) -> String {
        let variables = environment.keys.sorted().map { $0 + "=" + environment[$0]! }
        return (["/usr/bin/env", "-i"] + variables + [binary.path] + arguments + extraArguments)
            .map(SessionTerminal.shellQuoted).joined(separator: " ")
    }

    func terminalCommand(directory: URL) -> String {
        let quote = SessionTerminal.shellQuoted
        let invocation = invocation()
        return "/bin/sh -c " + quote("cd " + quote(directory.path) + " && exec " + invocation)
    }
}
