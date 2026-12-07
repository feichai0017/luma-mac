import Foundation
import Darwin

@main
struct RemoteDriveSmoke {
    struct Failure: Error { let message: String }
    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        if !condition() { throw Failure(message: message) }
    }
    static func fakeRclone(_ args: [String]) -> Never {
        guard args.count > 5, args[0] == "--config", args[2...4] == ["--ask-password=false", "--log-level", "ERROR"] else { exit(9) }
        if args[5] == "listremotes" {
            guard args.count == 7 && args.last == "--json" else { exit(2) }
            print(#"[{"name":"My Drive","type":"drive"},{"name":"OD","type":"onedrive"},{"name":"DB","type":"dropbox"},{"name":"Local","type":"local"},{"name":":local,flag","type":"drive"}]"#)
            exit(0)
        }
        guard args[5] == "lsjson", args.contains("--max-depth"), args[args.count-2] == "--", let path = args.last else { exit(2) }
        if path == "OD:" { sleep(25); exit(3) }
        if path == "DB:" {
            FileHandle.standardError.write(Data("fixture-secret-must-not-appear".utf8)); exit(5)
        }
        if args.contains("--min-size") {
            guard args.contains("100M") && args.contains("--files-only") else { exit(3) }
            print(#"[{"Name":"big.bin","Size":104857600,"IsDir":false}]"#); exit(0)
        }
        if path == "My Drive:folder $ (quoted)" {
            print("[")
            for n in 0..<5000 {
                print("{\"Name\":\"n" + String(n) + String(repeating: "x", count: 340) + "\",\"Size\":42,\"IsDir\":false}" + (n < 4999 ? "," : ""))
            }
            print("]"); exit(0)
        }
        guard path == "My Drive:" else { exit(2) }
        print(#"[{"Name":"folder $ (quoted)","Size":-1,"IsDir":true},{"Name":"dup","Size":-1,"IsDir":true},{"Name":"dup","Size":-1,"IsDir":true},{"Name":"../bad","Size":0,"IsDir":true},{"Name":"a","Size":8,"IsDir":false},{"Name":"b","Size":150,"IsDir":false}]"#)
        exit(0)
    }
    @MainActor static func wait(_ model: RemoteDrive) async throws {
        let limit = Date().addingTimeInterval(6)
        while model.busy && Date() < limit { try await Task.sleep(nanoseconds: 12_000_000) }
        try check(!model.busy, "Fixture timed out")
    }
    @MainActor static func main() async throws {
        if CommandLine.arguments.dropFirst().first == "--config" { fakeRclone(Array(CommandLine.arguments.dropFirst())) }
        let installed = RemoteDriveInstallation(executable: URL(fileURLWithPath: CommandLine.arguments[0]), config: URL(fileURLWithPath: "/fixture/rclone.conf"))
        let model = RemoteDrive(installation: installed)
        try check(!model.busy && model.account == nil && model.accounts.isEmpty, "Unexpected connection on init")
        model.connect(); try await wait(model)
        try check(Set(model.accounts.map(\.type)) == ["drive","dropbox","onedrive"], "Backend allowlist")
        let remote = try unwrap(model.accounts.first { $0.type == "drive" })
        model.open(remote); try await wait(model)
        try check(model.entries.count == 6 && model.entries.filter { !$0.folder }.first?.name == "b", "Initial listing and sort")
        let dup = try unwrap(model.entries.first { $0.name == "dup" })
        model.enter(dup)
        try check(!model.busy && model.components.isEmpty, "Duplicate path accepted")
        let traversal = try unwrap(model.entries.first { $0.name == "../bad" })
        model.enter(traversal)
        try check(!model.busy && model.components.isEmpty, "Escaping path accepted")
        let folder = try unwrap(model.entries.first { $0.name.contains("quoted") })
        model.enter(folder); try await wait(model)
        try check(model.components == [folder.name] && model.partial && model.entries.count == 2000, "Bounded stream or safe path failure")
        model.up(); try await wait(model)
        try check(model.components.isEmpty && !model.partial, "Parent navigation failed")
        model.filterLarge(true); try await wait(model)
        try check(model.largeOnly && model.entries.count == 1 && model.entries.first?.name == "big.bin", "Large file filter")
        model.open(try unwrap(model.accounts.first { $0.type == "dropbox" })); try await wait(model)
        try check(model.message?.contains("5") == true && model.message?.contains("fixture-secret") != true, "Failure or stderr redaction")
        model.open(try unwrap(model.accounts.first { $0.type == "onedrive" })); model.cancel(); try await wait(model)
        try check(model.message?.contains("取消") == true, "Cancelled listing")
        print("PASS: offline listing, supported providers, literal navigation, ambiguity checks, bounded sampling, large files, failures and cancellation")
    }
    static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(message: "Missing fixture") }
        return value
    }
}
