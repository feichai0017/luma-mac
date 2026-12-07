import Foundation

enum ConnectClient: String, CaseIterable, Codable { case codex = "Codex", claude = "Claude Code", opencode = "OpenCode" }

enum AgentClientConfig {
    static func json(_ value: Any) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys,.withoutEscapingSlashes]) else { return "" }
        return String(decoding:data,as:UTF8.self)
    }
    static func quoted(_ str: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject:str,options:[.fragmentsAllowed,.withoutEscapingSlashes])
        return data.map { String(decoding:$0,as:UTF8.self) } ?? "\"\""
    }
    static func mcp(for client: ConnectClient, executable: String) -> String {
        switch client {
        case .codex: return "[mcp_servers.luma]\ncommand = " + quoted(executable) + "\nargs = [\"mcp\"]"
        case .claude: return json(["mcpServers":["luma":["command":executable,"args":["mcp"] as Any]]])
        case .opencode: return json(["mcp":["luma":["type":"local","command":[executable,"mcp"] as Any]]])
        }
    }
    static func model(for client: ConnectClient, endpoint:String, model:String, env:String) -> String? {
        guard endpoint.utf8.count <= 1024, endpoint.rangeOfCharacter(from:.whitespacesAndNewlines) == nil, let url = URLComponents(string:endpoint), let host = url.host, !host.isEmpty,
              url.scheme == "https" || (url.scheme == "http" && ["localhost","127.0.0.1","[::1]","::1"].contains(host)),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              model.range(of:"^[A-Za-z0-9][A-Za-z0-9_./:-]{0,159}$",options:.regularExpression) != nil,
              env.range(of:"^[A-Z_][A-Z0-9_]{0,79}$",options:.regularExpression) != nil else { return nil }
        switch client {
        case .codex:
            return """
            model_provider = "luma"
            model = \(quoted(model))

            [model_providers.luma]
            name = "Luma"
            base_url = \(quoted(endpoint))
            env_key = \(quoted(env))
            wire_api = "responses"
            """
        case .claude:
            // Claude's shell reads its documented variable. The settings file contains no secret.
            return json(["env":["ANTHROPIC_BASE_URL":endpoint,"ANTHROPIC_MODEL":model]])
        case .opencode:
            return json(["provider":["luma":["npm":"@ai-sdk/openai-compatible","name":"Luma","options":["baseURL":endpoint,"apiKey":"{env:"+env+"}"],"models":[model:["name":model]]] as [String:Any]],"model":"luma/"+model])
        }
    }
}

struct SavedModelEndpoint: Codable, Identifiable {
    var id = UUID()
    let client: ConnectClient
    let endpoint, model, env: String

    var command: String? {
        guard let config = AgentClientConfig.model(for:client,endpoint:endpoint,model:model,env:env) else { return nil }
        let quote = SessionTerminal.shellQuoted
        switch client {
        case .codex:
            let attrs = [("name","Luma"),("base_url",endpoint),("env_key",env),("wire_api","responses")].map { $0.0 + " = " + AgentClientConfig.quoted($0.1) }.joined(separator:", ")
            return "codex -c " + quote("model=" + AgentClientConfig.quoted(model)) + " -c " + quote("model_provider=\"luma\"") + " -c " + quote("model_providers.luma={" + attrs + "}")
        case .claude:
            return "env " + quote("ANTHROPIC_BASE_URL=" + endpoint) + " " + quote("ANTHROPIC_MODEL=" + model) + " claude"
        case .opencode:
            guard let data = config.data(using:.utf8), let obj = try? JSONSerialization.jsonObject(with:data),
                  let compact = try? JSONSerialization.data(withJSONObject:obj,options:[.withoutEscapingSlashes]) else { return nil }
            return "env " + quote("OPENCODE_CONFIG_CONTENT=" + String(decoding:compact,as:UTF8.self)) + " opencode"
        }
    }
}
