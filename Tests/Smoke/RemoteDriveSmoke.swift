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
        if args.contains("--hash") {
            guard args.contains("--recursive"), args.contains("--files-only"), args.contains("--no-modtime"),
                  args.contains("8"), path == "My Drive:folder $ (quoted)", args.contains("--drive-skip-shortcuts") else { exit(6) }
            let hash = String(repeating: "A", count: 64)
            let weak = String(repeating: "f", count: 32)
            func record(_ path: String, _ id: String, _ size: Int, _ hashes: [String: String]) -> [String: Any] {
                ["Path": path, "ID": id, "Size": size, "IsDir": false, "Hashes": hashes]
            }
            let rows = [record("copy1.zip", "id-1", 42, ["SHA-256": hash]),
                        record("sub/copy2.zip", "id-2", 42, ["sha256": hash.lowercased()]),
                        record("size-changed", "different-size", 41, ["SHA-256": hash]),
                        record("weak1", "w1", 42, ["MD5": weak]), record("weak2", "w2", 42, ["MD5": weak]),
                        record("alias", "id-3", 42, ["SHA-256": hash]), record("alias-again", "id-3", 42, ["SHA-256": hash]),
                        record("missing", "", 42, ["SHA-256": hash]), record("bad-hash", "bad", 42, ["SHA-256": "xyz"]),
                        record("../outside", "escape", 42, ["SHA-256": hash])]
            let encoded = try! JSONSerialization.data(withJSONObject: rows)
            FileHandle.standardOutput.write(encoded)
            exit(0)
        }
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
        model.scanDuplicates(); try await wait(model)
        let duplicateReport = try unwrap(model.duplicateReport)
        try check(duplicateReport.inspected == 10 && duplicateReport.comparable == 3 && duplicateReport.groups.count == 1,
                  "only use strong provider hashes and distinct IDs")
        let matched = duplicateReport.groups[0]
        try check(matched.size == 42 && matched.algorithm == "SHA-256" && matched.members.map(\.id) == ["id-1", "id-2"], "digest grouping")
        try check(RemoteDuplicateReport.googleFileURL(matched.members[0], account: remote)?.host == "drive.google.com", "fixed Google file link")
        let other = RemoteAccount(name: "Another", type: "dropbox")
        try check(RemoteDuplicateReport.googleFileURL(matched.members[0], account: other) == nil, "wrong provider link")
        let hex = String(repeating: "a", count: 64)
        let rows = """
        [
        {"Path":"a","Size":4,"IsDir":false,"ID":"one","Hashes":{"DropboxHash":"\(hex)"}},
        {"Path":"b","Size":4,"IsDir":false,"ID":"two","Hashes":{"DropboxHash":"\(hex)"}},
        {"Path":"partial
        """
        let db = try RemoteDuplicateReport.parse(rows, truncated: true, account: other)
        try check(db.partial && db.groups.count == 1 && db.comparable == 2 && db.groups[0].algorithm == "DropboxHash", "partial Dropbox records")
        let mismatch = try RemoteDuplicateReport.parse(rows, truncated: true, account: remote)
        try check(mismatch.groups.isEmpty && mismatch.comparable == 0, "disallow provider-specific hash from other backend")
        let reference = RemoteComparisonFolder(account:other,components:["a"],report:db)
        let solo = try RemoteDuplicateReport.parse("[{\"Path\":\"third\",\"Size\":4,\"IsDir\":false,\"ID\":\"third-id\",\"Hashes\":{\"DropboxHash\":\"" + hex + "\"}}]", truncated:false,account:other)
        let second = RemoteAccount(name:"second",type:"dropbox")
        let across = reference.compare(with:.init(account:second,components:["b"],report:solo))
        try check(across.count == 1 && across[0].members.map(\.path).contains("second:b/third"), "compare singleton across accounts with locations")
        try check(reference.compare(with:.init(account:second,components:[],report:db)).isEmpty, "exclude shared object identities")
        try check(reference.compare(with:reference).isEmpty, "distinct accounts required")
        model.up(); try await wait(model)
        try check(model.duplicateReport == nil, "do not retain query across remote folders")
        try check(model.components.isEmpty && !model.partial, "Parent navigation failed")
        model.filterLarge(true); try await wait(model)
        try check(model.largeOnly && model.entries.count == 1 && model.entries.first?.name == "big.bin", "Large file filter")
        model.open(try unwrap(model.accounts.first { $0.type == "dropbox" })); try await wait(model)
        try check(model.message?.contains("5") == true && model.message?.contains("fixture-secret") != true, "Failure or stderr redaction")
        model.open(try unwrap(model.accounts.first { $0.type == "onedrive" })); model.cancel(); try await wait(model)
        try check(model.message?.contains("取消") == true, "Cancelled listing")
        print("PASS: offline listing, supported providers, literal navigation, ambiguity checks, bounded sampling, large files, strong-hash duplicate groups, aliases, partial hashes, failures and cancellation")
    }
    static func unwrap<T>(_ value: T?) throws -> T {
        guard let value else { throw Failure(message: "Missing fixture") }
        return value
    }
}
