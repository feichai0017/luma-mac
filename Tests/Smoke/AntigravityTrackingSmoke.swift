import Foundation

@main struct AntigravityTrackingSmoke {
    static func check(_ ok: Bool) throws {
        if !ok { throw CocoaError(.fileReadCorruptFile) }
    }

    static func main() throws {
        if CommandLine.arguments[1] == "--check-symlink" {
            let resolved = MCPAutoSetup.installedLuma()
            try check(resolved.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } ==
                URL(fileURLWithPath: CommandLine.arguments[2]).resolvingSymlinksInPath().path)
            print("Verified installed app through a Cask-style command symlink")
            return
        }
        let home = URL(fileURLWithPath: CommandLine.arguments[1]).appendingPathComponent("test-user")
        let file = home.appendingPathComponent(".gemini/antigravity-cli/settings.json")
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("{\n  \"other\": {\"enabled\":true}\n}\n".utf8)
        try original.write(to: file)
        let hook = try AntigravityStatusLine(home: home, executable: "/tmp/Mac's tool")
        try check(try hook.state() == .available)
        try hook.setEnabled(true)
        try hook.setEnabled(true)
        try check(try hook.state() == .installed)
        let settings = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
        try check((settings["statusLine"] as? [String: String])?["command"] == "'/tmp/Mac'\\''s tool' agent antigravity-status")
        let message = #"{"product":"antigravity","email":"a@example.invalid","conversation_id":"abc","plan_tier":"Pro","model":{"display_name":"Example"},"context_window":{"used_percentage":27}}"#
        let text = try hook.receive(Data(message.utf8))
        try check(!text.contains("example.invalid") && text.contains("27%") && text.contains("Example"))
        let first = try AntigravityStatusEvidence.current(home: home)
        try check(first?.plan == "Pro")
        try hook.setEnabled(false)
        try check(try AntigravityStatusEvidence.current(home: home) == nil)
        try check(try AntigravityStatusEvidence.load(home: home).accounts.count == 1)
        try hook.setEnabled(true)
        _ = try hook.receive(Data(message.replacingOccurrences(of: "a@", with: "b@").utf8))
        try check(try AntigravityStatusEvidence.current(home: home)?.id != first?.id)
        _ = try hook.receive(Data(#"{"product":"antigravity","agent_state":"authenticating"}"#.utf8))
        try check(try AntigravityStatusEvidence.current(home: home) == nil)
        try AntigravityStatusEvidence.clear(home: home)
        try hook.setEnabled(false)
        try hook.setEnabled(false)
        try check(try Data(contentsOf: file) == original)
        let custom = Data(#"{"statusLine":{"type":"command","command":"other"}}"#.utf8)
        try custom.write(to: file)
        try check(try hook.state() == .conflict)
        for enabled in [true, false] {
            do { try hook.setEnabled(enabled); throw CocoaError(.fileWriteUnknown) } catch is CatalogFailure {}
            try check(try Data(contentsOf: file) == custom)
        }
        let target = home.appendingPathComponent("outside.json")
        try fm.moveItem(at: file, to: target)
        try fm.createSymbolicLink(at: file, withDestinationURL: target)
        do { try hook.setEnabled(true); throw CocoaError(.fileWriteUnknown) } catch is CatalogFailure {}
        try check(try Data(contentsOf: target) == custom)
        print("Antigravity status line: attach, switch, sign-out, privacy, detach and conflict handling passed")
    }
}
