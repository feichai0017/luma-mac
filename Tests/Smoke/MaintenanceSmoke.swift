import Darwin
import Foundation

@main
struct MaintenanceSmoke {
    struct Failure: Error { let message: String }
    static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func fixture(_ args: [String]) -> Never {
        if args == ["--dns"] { print("resolver #1"); exit(0) }
        if args == ["destinationinfo"] { print("No destinations configured."); exit(1) }
        guard args.count == 2, args[1].hasPrefix("/") else { exit(2) }
        switch args[0] {
        case "info":
            FileHandle.standardOutput.write(Data(repeating: 0x41, count: 90_000))
            print("\nVolume info complete")
            exit(0)
        case "isexcluded": print("[Excluded] " + args[1]); exit(0)
        case "-s": print("Indexing enabled."); exit(0)
        case "listlocalsnapshots": print("Permission denied."); exit(7)
        case "verifyVolume": sleep(30); exit(1)
        default: exit(2)
        }
    }

    @MainActor
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2 || ["destinationinfo","--dns"].contains(args.first ?? "") { fixture(args) }
        guard args.count == 1 else { exit(2) }
        let test = URL(fileURLWithPath: CommandLine.arguments[0])
        let tmp = URL(fileURLWithPath: args[0])
        let desk = MaintenanceDesk(home: tmp, resolve: { _ in test })
        try check(desk.volume != nil && desk.status == .idle, "volume lookup or unintended command")
        try check(AppleMaintenance.snapshots.command.hasSuffix("thinlocalsnapshots / 1000000000 1"), "bounded startup-volume thinning")
        try check(AppleMaintenance.spotlight.command.hasSuffix("mdutil -E /"), "single volume indexing")
        try check(AppleMaintenance.dns.command.hasSuffix("killall -HUP mDNSResponder"), "fixed resolver process")
        let expectations: [(MaintenanceAction, MaintenanceDesk.Status, String)] = [
            (.info, .success, "Volume info complete"), (.spotlight, .success, "Indexing enabled."),
            (.snapshots, .failed, "命令退出码 7"), (.destinations, .failed, "No destinations configured."),
            (.exclusion, .success, "[Excluded] " + tmp.appendingPathComponent("my document.txt").path),
            (.dns, .success, "resolver #1"), (.verify, .cancelled, "")
        ]
        for (action, status, text) in expectations {
            desk.run(action, item: action == .exclusion ? tmp.appendingPathComponent("my document.txt") : nil)
            if action == .verify { desk.cancel() }
            let deadline = Date().addingTimeInterval(6)
            while desk.status == .running && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            try check(desk.status == status, "wrong status for " + action.rawValue)
            if !text.isEmpty { try check(desk.output.contains(text), "wrong output for " + action.rawValue) }
            if action == .info { try check(desk.truncated && desk.output.utf8.count <= 65_536, "unbounded output") }
        }
        desk.run(.exclusion)
        try check(desk.status == .failed && desk.output.contains("选择"), "cannot query an unspecified file")
        try check(MaintenanceAction.dns.arguments(volume: nil) == ["--dns"] && MaintenanceAction.destinations.arguments(volume: nil) == ["destinationinfo"],
                  "system-wide reads work without a volume")
        try check(MaintenanceAction.verify.arguments(volume: nil) == nil, "volume commands remain scoped")
        let missing = MaintenanceDesk(home: tmp, resolve: { _ in tmp.appendingPathComponent("unavailable-command") })
        missing.run(.info)
        try check(missing.status == .failed && !missing.output.isEmpty, "launch error not reported")
        for a in MaintenanceAction.allCases {
            try check(FileManager.default.isExecutableFile(atPath: a.executable.path), "Apple command unavailable")
        }
        print("PASS: actual volume lookup, fixed executable paths, seven fixture routes, bounded output, process cancellation and failures")
    }
}
