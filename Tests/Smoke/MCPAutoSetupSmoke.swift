import Darwin
import Foundation

@main
struct MCPAutoSetupSmoke {
    static func main() throws {
        let fm = FileManager.default
        let scratch = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let home = scratch.appendingPathComponent("test-user")
        let bin = scratch.appendingPathComponent("tools")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        if CommandLine.arguments.count == 3, ["--native", "--remove"].contains(CommandLine.arguments[2]) {
            let removing = CommandLine.arguments[2] == "--remove"
            let e = ProcessInfo.processInfo.environment
            let bins = ["CODEX_BIN","CLAUDE_BIN","OPENCODE_BIN","GEMINI_BIN"].compactMap { e[$0] }.map { URL(fileURLWithPath: $0).deletingLastPathComponent().path }
            let service = MCPAutoSetup(home:home,environment:[:], executable:e["LUMA_MCP_CLI"],
                                       binaryDirectories:bins + ["/opt/homebrew/bin","/usr/local/bin"])
            for client in MCPAutoSetup.Client.allCases {
                let row = service.inspect(client)
                guard row.state == (removing ? .registered : .available) else { throw CatalogFailure(client.title + " " + row.state.label) }
                let result = try service.apply(row,remove:removing)
                precondition(result.state == (removing ? .available : .registered))
            }
            return
        }
        let executable = scratch.appendingPathComponent("Luma CLI's test").path
        let service = MCPAutoSetup(home: home, environment: [:], executable: executable, binaryDirectories: [bin.path])
        func put(_ text: String, _ url: URL) throws {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: url)
        }
        func fixture(_ client: MCPAutoSetup.Client, _ script: String) throws {
            let path = bin.appendingPathComponent(client.rawValue)
            try put("#!/bin/sh\n" + script + "\n",path)
            try fm.setAttributes([.posixPermissions:0o700], ofItemAtPath:path.path)
        }

        let claudeFile = home.appendingPathComponent(".claude.json")
        let original = #"{"mcpServers":{"existing":{"command":"keep"}},"projects":{"a":true},"version":9223372036854775807}"#
        precondition(service.inspect(.claude).state == .absent)
        try fixture(.claude, "exit 1")
        try put(original, claudeFile)
        let initial = service.inspect(.claude)
        precondition(initial.state == .available)
        let installed = try service.apply(initial, remove: false)
        precondition(installed.state == .registered)
        let persisted = try String(contentsOf:claudeFile, encoding:.utf8)
        precondition(persisted.contains("9223372036854775807"))
        let repeatInstall = try service.apply(initial, remove: false)
        precondition(repeatInstall == installed)
        try put(persisted + "\n",claudeFile)
        do { _ = try service.apply(installed, remove:true); preconditionFailure("stale review applied") } catch is CatalogFailure {}
        let removed = try service.apply(service.inspect(.claude), remove:true)
        precondition(removed.state == .available)
        let restored = try String(contentsOf:claudeFile, encoding:.utf8)
        precondition(restored == original + "\n")
        try put(#"{"mcpServers":{"luma":{"command":"personal"}}}"#, claudeFile)
        precondition(service.inspect(.claude).state == .conflict)

        let geminiFile = home.appendingPathComponent(".gemini/settings.json")
        try fixture(.gemini, "exit 1")
        let gemini = "{\n  // credentials in unrelated sections must stay byte-for-byte unchanged\n  \"mcpServers\": { /* before */ \"other\": { \"command\": \"keep\", }, },\n  \"project\": \"brace } in string\",\n}"
        try put(gemini,geminiFile)
        let geminiReady = try service.apply(service.inspect(.gemini),remove:false)
        precondition(geminiReady.state == .registered)
        _ = try service.apply(geminiReady,remove:true)
        let restoredGemini = try String(contentsOf:geminiFile, encoding:.utf8)
        precondition(restoredGemini == gemini)
        try put(#"{"mcpServers":{}, "mcpServers":{}}"#,geminiFile)
        guard case .unavailable = service.inspect(.gemini).state else { preconditionFailure("duplicate section") }
        try fm.removeItem(at: geminiFile)
        try fm.createSymbolicLink(at: geminiFile,withDestinationURL:claudeFile)
        guard case .unavailable = service.inspect(.gemini).state else { preconditionFailure("symlink followed") }
        try fm.removeItem(at: geminiFile)

        let customGemini = MCPAutoSetup(home:home,environment:["GEMINI_CLI_HOME":home.appendingPathComponent("testing").path],
                                           executable:executable,binaryDirectories:[bin.path])
        precondition(customGemini.inspect(.gemini).file.hasSuffix("/testing/.gemini/settings.json"))
        let openCodeFile = home.appendingPathComponent(".config/opencode/opencode.jsonc")
        for major in [1,2] {
            try fixture(.opencode, major == 1 ? "echo 1.19.6" : "echo 'opencode v2.4.5'")
            let base = "{ // user configuration\n  \"theme\": \"original\",\n}"
            try put(base,openCodeFile)
            let linked = try service.apply(service.inspect(.opencode),remove:false)
            precondition(linked.state == .registered)
            let config = try JSONSerialization.jsonObject(with: Data(contentsOf:openCodeFile), options:[.json5Allowed]) as! [String:Any]
            let mcp = config["mcp"] as! [String:Any]
            let entry = ((major == 1 ? mcp : mcp["servers"] as! [String:Any])["luma"] as! [String:Any])
            precondition(entry["command"] as? [String] == [executable,"mcp"] && config["theme"] as? String == "original")
            _ = try service.apply(linked,remove:true)
        }
        let openCodeJSON = home.appendingPathComponent(".config/opencode/opencode.json")
        try put("{}",openCodeJSON)
        guard case .unavailable = service.inspect(.opencode).state else { preconditionFailure("multiple global configs") }

        // Validate TOML with the real Codex parser when installed. The entire lifecycle is in a temporary HOME.
        let systemPath = ProcessInfo.processInfo.environment["PATH"] ?? ""
        let native = MCPAutoSetup(home:home,environment:[:],executable:executable,
                                  binaryDirectories: ["/opt/homebrew/bin","/usr/local/bin"] + systemPath.split(separator:":").map(String.init))
        if native.inspect(.codex).state != .absent {
            let file = home.appendingPathComponent(".codex/config.toml")
            let original = "model = \"fixture\"\n# preserved comment\n[mcp_servers.other]\ncommand = \"/bin/false\"\n"
            try put(original,file)
            let before = native.inspect(.codex)
            precondition(before.state == .available, before.state.label)
            let linked = try native.apply(before,remove:false)
            let added = try String(contentsOf:file, encoding:.utf8)
            precondition(added.hasPrefix(original))
            try put(added + "startup_timeout_sec = 12\n",file)
            precondition(native.inspect(.codex).state == .conflict)
            try put(added,file)
            _ = try native.apply(linked,remove:true)
            let restored = try String(contentsOf:file, encoding:.utf8)
            precondition(restored == original)
            try put("[mcp_servers.'luma']\ncommand=\"/bin/false\"\n",file)
            precondition(native.inspect(.codex).state == .conflict)
            print("PASS Codex native parser, idempotent registration, later config edits and quoted-name conflict")
        }
        print("PASS Claude/Gemini/OpenCode 1 & 2, selected-file CAS, exact unrelated bytes and comments, duplicate keys, symlinks and removal")
    }
}
