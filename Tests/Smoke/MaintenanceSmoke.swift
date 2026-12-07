import Darwin
import Foundation

@main
struct MaintenanceSmoke {
    struct Failure: Error { let message: String }
    static func check(_ value: @autoclosure () -> Bool, _ message: String) throws {
        if !value() { throw Failure(message: message) }
    }

    static func fixture(_ args: [String]) -> Never {
        guard args.count == 2, args[1].hasPrefix("/") else { exit(2) }
        switch args[0] {
        case "info":
            FileHandle.standardOutput.write(Data(repeating: 0x41, count: 90_000))
            print("\nVolume info complete")
            exit(0)
        case "-s": print("Indexing enabled."); exit(0)
        case "listlocalsnapshots": print("Permission denied."); exit(7)
        case "verifyVolume": sleep(30); exit(1)
        default: exit(2)
        }
    }

    @MainActor
    static func main() async throws {
        let args = Array(CommandLine.arguments.dropFirst())
        if args.count == 2 { fixture(args) }
        guard args.count == 1 else { exit(2) }
        let test = URL(fileURLWithPath: CommandLine.arguments[0])
        let tmp = URL(fileURLWithPath: args[0])
        let desk = MaintenanceDesk(home: tmp, resolve: { _ in test })
        try check(desk.volume != nil && desk.status == .idle, "volume lookup or unintended command")
        let expectations: [(MaintenanceAction, MaintenanceDesk.Status, String)] = [
            (.info, .success, "Volume info complete"), (.spotlight, .success, "Indexing enabled."),
            (.snapshots, .failed, "命令退出码 7"), (.verify, .cancelled, "")
        ]
        for (action, status, text) in expectations {
            desk.run(action)
            if action == .verify { desk.cancel() }
            let deadline = Date().addingTimeInterval(6)
            while desk.status == .running && Date() < deadline { try await Task.sleep(nanoseconds: 10_000_000) }
            try check(desk.status == status, "wrong status for " + action.rawValue)
            if !text.isEmpty { try check(desk.output.contains(text), "wrong output for " + action.rawValue) }
            if action == .info { try check(desk.truncated && desk.output.utf8.count <= 65_536, "unbounded output") }
        }
        let missing = MaintenanceDesk(home: tmp, resolve: { _ in tmp.appendingPathComponent("unavailable-command") })
        missing.run(.info)
        try check(missing.status == .failed && !missing.output.isEmpty, "launch error not reported")
        for a in MaintenanceAction.allCases {
            try check(FileManager.default.isExecutableFile(atPath: a.executable.path), "Apple command unavailable")
        }
        print("PASS: actual volume lookup, fixed executable paths, four fixture routes, bounded output, process cancellation and failures")
    }
}
