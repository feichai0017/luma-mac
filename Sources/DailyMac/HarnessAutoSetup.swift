import CryptoKit
import Darwin
import Foundation

/// The Web profile accepts an extra Cordis patch on the command line. Keeping
/// this patch in Luma lets Harness retain ownership of its profile and login.
struct HarnessAutoSetup {
    let home: URL
    let applicationDirectories: [URL]
    let binDirectories: [URL]
    let dshHome: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         applicationDirectories: [URL]? = nil, binDirectories: [URL]? = nil,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.home = home.resolvingSymlinksInPath()
        if let raw = environment["DSH_HOME"], raw.hasPrefix("/"), raw.utf8.count < 4096,
           !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
            self.dshHome = URL(fileURLWithPath: raw, isDirectory: true).standardizedFileURL
        } else { self.dshHome = self.home.appendingPathComponent(".dsh", isDirectory: true) }
        self.applicationDirectories = applicationDirectories ?? [home.appendingPathComponent("Applications"), URL(fileURLWithPath: "/Applications")]
        self.binDirectories = binDirectories ?? [home.appendingPathComponent(".local/bin"),
                                                URL(fileURLWithPath: "/opt/homebrew/bin"), URL(fileURLWithPath: "/usr/local/bin")]
    }

    var desktop: URL? {
        applicationDirectories.map { $0.appendingPathComponent("DeepSeek Harness.app") }.first {
            Bundle(url: $0)?.bundleIdentifier == "com.deepseek.dsh"
        }
    }

    var cli: URL? {
        let bundled = desktop?.appendingPathComponent("Contents/Resources/runtime/cli/bin/dsh")
        return ([bundled].compactMap { $0 } + binDirectories.map { $0.appendingPathComponent("dsh") })
            .first { FileManager.default.isExecutableFile(atPath: $0.path) && (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == false }
    }

    struct Launch {
        let cli: URL
        let patch: URL
        var arguments: [String] { ["web", "--patch", patch.path, "--host", "127.0.0.1", "--port", "0"] }
    }

    var directory: URL { home.appendingPathComponent("Library/Application Support/Luma/HarnessLaunch", isDirectory: true) }
    private let permissionName = "account-observer-v1"
    private let saltName = "account-salt-v1"

    var accountObservationEnabled: Bool {
        (try? withDirectory(create: false) { try permission($0) != nil }) ?? false
    }

    func setAccountObservationEnabled(_ enabled: Bool) throws {
        try withDirectory(create: true) { dir in
            if !enabled {
                guard unlinkat(dir, permissionName, 0) == 0 || errno == ENOENT else { throw CocoaError(.fileWriteNoPermission) }
                return
            }
            if try permission(dir) != nil { return }
            try ensureSalt(dir)
            try write(Data(UUID().uuidString.utf8), dir: dir, name: permissionName)
        }
    }

    func ensureSalt(_ dir: Int32) throws {
        if let salt = try read(dir, name: saltName, limit: 64) {
            guard salt.count == 64 else { throw CocoaError(.fileReadCorruptFile) }
        } else {
            let random = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "")
            try write(Data(random.utf8), dir: dir, name: saltName)
        }
    }

    func permission(_ dir: Int32, name: String = "account-observer-v1") throws -> String? {
        guard let data = try read(dir, name: name, limit: 36) else { return nil }
        let value = String(decoding: data, as: UTF8.self)
        guard UUID(uuidString: value) != nil, try read(dir, name: saltName, limit: 64)?.count == 64 else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return value
    }

    func observerSource() throws -> Data {
        let resource = "HarnessAccountObserver"
        if let url = Bundle.main.url(forResource: resource, withExtension: "mjs") { return try Data(contentsOf: url) }
        // The Cask CLI can invoke the app executable through a symlink. Bundle.main
        // may then lose its resources; resolve the running image before using SwiftPM.
        var bytes = [CChar](repeating: 0, count: 4096)
        if proc_pidpath(getpid(), &bytes, UInt32(bytes.count)) > 0 {
            let image = URL(fileURLWithPath: String(cString: bytes)).resolvingSymlinksInPath().standardizedFileURL
            let app = image.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            if let bundle = Bundle(url: app), bundle.bundleIdentifier == "org.lumaworkbench.DailyMac",
               bundle.executableURL?.resolvingSymlinksInPath().standardizedFileURL.path == image.path {
                guard let url = bundle.url(forResource: resource, withExtension: "mjs") else { throw CocoaError(.fileNoSuchFile) }
                return try Data(contentsOf: url)
            }
        }
        #if SWIFT_PACKAGE
        guard let url = Bundle.module.url(forResource: resource, withExtension: "mjs") else { throw CocoaError(.fileNoSuchFile) }
        #else
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Resources/" + resource + ".mjs")
        #endif
        return try Data(contentsOf: url)
    }

    func prepare(luma: URL, observeAccount: Bool = false) throws -> Launch {
        guard let cli, luma.isFileURL, luma.path.hasPrefix("/"), !luma.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              FileManager.default.isExecutableFile(atPath: luma.path) else { throw CocoaError(.fileNoSuchFile) }
        let config: [String: Any] = ["serverName": "luma", "transport": "stdio", "command": luma.path, "args": ["mcp"]]
        var entries: [[String: Any]] = [["id": "luma-workbench-mcp", "name": "@deepseek-ai/dsh-mcp-client", "config": config]]
        return try withDirectory(create: true) { dir in
            if observeAccount {
                guard let grant = try permission(dir) else { throw CocoaError(.fileReadNoPermission) }
                let module = try publish(try observerSource(), dir: dir, ext: "mjs")
                entries.append(["id": "luma-harness-account", "name": module.path, "config": ["grant": grant]])
            }
            let data = try JSONSerialization.data(withJSONObject: [["insert": entries]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            return Launch(cli: cli, patch: try publish(data, dir: dir, ext: "yml"))
        }
    }

    func withDirectory<T>(create: Bool, _ action: (Int32) throws -> T) throws -> T {
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else { throw CocoaError(.fileWriteNoPermission) }
        if create {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        }
        let dir = open(directory.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY)
        guard dir >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0, flock(dir, LOCK_EX) == 0 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        return try action(dir)
    }

    func read(_ dir: Int32, name: String, limit: Int) throws -> Data? {
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else {
            if errno == ENOENT { return nil }
            throw CocoaError(.fileReadNoPermission)
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_nlink == 1, info.st_mode & 0o077 == 0, info.st_size <= limit else { throw CocoaError(.fileReadCorruptFile) }
        return try handle.read(upToCount: limit + 1) ?? Data()
    }

    func publish(_ data: Data, dir: Int32, ext: String) throws -> URL {
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let name = digest + "." + ext
        if let existing = try read(dir, name: name, limit: data.count) {
            guard existing == data else { throw CocoaError(.fileReadCorruptFile) }
        } else { try write(data, dir: dir, name: name) }
        return directory.appendingPathComponent(name)
    }

    func write(_ data: Data, dir: Int32, name: String) throws {
        let temporary = UUID().uuidString
        let fd = openat(dir, temporary, O_WRONLY | O_EXCL | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close(); unlinkat(dir, temporary, 0) }
        try handle.write(contentsOf: data)
        try handle.synchronize()
        guard renameatx_np(dir, temporary, dir, name, UInt32(RENAME_EXCL)) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
