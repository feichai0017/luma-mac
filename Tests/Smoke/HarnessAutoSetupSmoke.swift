import Darwin
import Foundation

@main
struct HarnessAutoSetupSmoke {
    static func main() throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[2].hasPrefix("--desktop-") {
            let setup = HarnessAutoSetup(home: URL(fileURLWithPath: CommandLine.arguments[1]))
            switch CommandLine.arguments[2] {
            case "--desktop-connect": try setup.connectDesktop()
            case "--desktop-disconnect": try setup.disconnectDesktop()
            case "--desktop-check": break
            default: exit(2)
            }
            print(try setup.desktopConnection().rawValue)
            return
        }
        if CommandLine.arguments.count == 4, CommandLine.arguments[2] == "--observe" {
            let home = URL(fileURLWithPath: CommandLine.arguments[1])
            let setup = HarnessAutoSetup(home: home)
            try setup.setAccountObservationEnabled(true)
            let launch = try setup.prepare(luma: URL(fileURLWithPath: CommandLine.arguments[3]), observeAccount: true)
            print(launch.patch.path)
            return
        }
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
        precondition(!setup.accountObservationEnabled)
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
        precondition(patches[0]["insert"]!.count == 1)
        do { _ = try setup.prepare(luma: luma, observeAccount: true); preconditionFailure("missing grant accepted") } catch {}
        try setup.setAccountObservationEnabled(true)
        precondition(setup.accountObservationEnabled)
        let tracking = try setup.prepare(luma: luma, observeAccount: true)
        let payload = try JSONSerialization.jsonObject(with: Data(contentsOf: tracking.patch)) as! [[String: [[String: Any]]]]
        let observer = payload[0]["insert"]![1]
        precondition(observer["id"] as? String == "luma-harness-account")
        let script = URL(fileURLWithPath: observer["name"] as! String)
        let attrs = try fm.attributesOfItem(atPath: script.path)
        precondition(attrs[.posixPermissions] as? Int == 0o600)
        try setup.setAccountObservationEnabled(false)
        precondition(!setup.accountObservationEnabled)
        try setup.setAccountObservationEnabled(true)
        let replacement = try setup.prepare(luma: luma, observeAccount: true)
        precondition(replacement.patch != tracking.patch)
        print(replacement.patch.path)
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
