import Darwin
import Foundation

@main
struct HarnessAutoSetupSmoke {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { exit(2) }
        let fm = FileManager.default
        let root = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
        let home = root.appendingPathComponent("user with ' quotes")
        let bin = root.appendingPathComponent("bin")
        try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        let fake = bin.appendingPathComponent("dsh")
        let luma = bin.appendingPathComponent("Luma test")
        let text = Data("#!/bin/sh\nexit 0\n".utf8)
        for exe in [fake, luma] {
            try text.write(to: exe)
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: exe.path)
        }
        let profile = home.appendingPathComponent(".dsh/profiles/web/cordis.patch.yml")
        try fm.createDirectory(at: profile.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = Data("# existing profile\n".utf8)
        try original.write(to: profile)
        let setup = HarnessAutoSetup(home: home, applicationDirectories: [], binDirectories: [bin])
        let plan = try setup.prepare(luma: luma)
        precondition(plan.cli == fake)
        let again = try setup.prepare(luma: luma)
        precondition(plan.patch == again.patch)
        precondition(plan.arguments == ["web", "--patch", plan.patch.path, "--host", "127.0.0.1", "--port", "0"])
        let data = try Data(contentsOf: plan.patch)
        let patches = try JSONSerialization.jsonObject(with: data) as! [[String: [[String: Any]]]]
        let entry = patches[0]["insert"]![0]
        let config = entry["config"] as! [String: Any]
        precondition(entry["name"] as? String == "@deepseek-ai/dsh-mcp-client" && config["command"] as? String == luma.path)
        precondition(config["serverName"] as? String == "luma" && config["args"] as? [String] == ["mcp"])
        let after = try Data(contentsOf: profile)
        precondition(after == original)
        try fm.removeItem(at: plan.patch)
        try fm.createSymbolicLink(at: plan.patch, withDestinationURL: profile)
        do { _ = try setup.prepare(luma: luma); preconditionFailure("accepted a replaced overlay") } catch {}
        let preserved = try Data(contentsOf: profile)
        precondition(preserved == original)
        print("PASS isolated Harness CLI discovery, scoped loopback launch, idempotent managed patch and original profile preservation")
    }
}
