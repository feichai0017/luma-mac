import Foundation

@main
struct LiteLLMConnectorSmoke {
    static func main() throws {
        func make(_ provider: LiteLLMUpstream = .openai, model: String = "example-model", alias: String = "local-agent",
                  url: String = "https://api.openai.com/v1", port: String = "4822") throws -> LiteLLMProfile {
            try LiteLLMProfile(upstream: provider, alias: alias, model: model, endpoint: url, port: port)
        }
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 4 {
            let valid = try make(model: "test-upstream", url: "http://127.0.0.1:" + args[2] + "/v1", port: args[3])
            let config = URL(fileURLWithPath: args[0])
            try valid.save(to: config)
            print(valid.launchCommand(executable: URL(fileURLWithPath: args[1]), config: config))
            return
        }
        for provider in LiteLLMUpstream.allCases {
            let profile = try make(provider, url: provider.endpoint)
            precondition(profile.key == provider.defaultKey && profile.yaml.contains(provider.provider + "/example-model"))
        }
        let custom = try make(url: "https://my-inference.example.org/v1")
        precondition(custom.key == LiteLLMProfile.customKey && custom.yaml.contains("os.environ/LUMA_LITELLM_CLIENT_KEY"))
        precondition(tryResult { try make(url: "https://api.openai.com:8443/v1") }?.key == LiteLLMProfile.customKey)
        for address in ["http://my-inference.example.org/v1", "https://user:password@host/v1", "https://host/api?key=secret",
                        "https://host/#private", "https://host/../secret", "https://host/%2e%2e", "https://ho_st/v1",
                        "file:///tmp/proxy", "http://127.0.0.1:4822/v1", "https://foo/\nx:", "http://127.0.0.1:65536/v1"] {
            precondition(tryResult { try make(url: address) } == nil, address)
        }
        precondition(tryResult { try make(.ollama, url: "https://external.example") } == nil)
        precondition(tryResult { try make(model: "test\nlitellm_settings:") } == nil)
        precondition(tryResult { try make(alias: "*") } == nil)
        precondition(tryResult { try make(port: "0") } == nil)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + " 'config.yaml")
        defer { try? FileManager.default.removeItem(at: temp) }
        try custom.save(to: temp)
        let mode = try FileManager.default.attributesOfItem(atPath: temp.path)[.posixPermissions] as? Int
        precondition(mode == 0o600)
        let command = custom.launchCommand(executable: URL(fileURLWithPath: "/temporary/tool's venv/litellm"), config: temp)
        precondition(command.contains("127.0.0.1") && command.contains("--host") && command.contains("LUMA_LITELLM_UPSTREAM_KEY"))
        print("PASS: four provider mappings, loopback command, provider-scoped environment keys, YAML, model and endpoint validation")
    }
    static func tryResult<T>(_ fn: () throws -> T) -> T? { try? fn() }
}
