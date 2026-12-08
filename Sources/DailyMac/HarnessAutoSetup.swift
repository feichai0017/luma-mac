import CryptoKit
import Darwin
import Foundation

/// The Web profile accepts an extra Cordis patch on the command line. Keeping
/// this patch in Luma lets Harness retain ownership of its profile and login.
struct HarnessAutoSetup {
    let home: URL
    let applicationDirectories: [URL]
    let binDirectories: [URL]

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
         applicationDirectories: [URL]? = nil, binDirectories: [URL]? = nil) {
        self.home = home.resolvingSymlinksInPath()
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

    func prepare(luma: URL) throws -> Launch {
        guard let cli, luma.isFileURL, luma.path.hasPrefix("/"), !luma.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              FileManager.default.isExecutableFile(atPath: luma.path) else { throw CocoaError(.fileNoSuchFile) }
        let config: [String: Any] = ["serverName": "luma", "transport": "stdio", "command": luma.path, "args": ["mcp"]]
        let entry: [String: Any] = ["id": "luma-workbench-mcp", "name": "@deepseek-ai/dsh-mcp-client", "config": config]
        let data = try JSONSerialization.data(withJSONObject: [["insert": [entry]]], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let directory = home.appendingPathComponent("Library/Application Support/Luma/HarnessLaunch", isDirectory: true)
        let fm = FileManager.default
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else { throw CocoaError(.fileWriteNoPermission) }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let dir = open(directory.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_DIRECTORY)
        guard dir >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(dir) }
        var info = stat()
        guard fstat(dir, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              flock(dir, LOCK_EX) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        let name = digest + ".yml"
        let patch = directory.appendingPathComponent(name)
        let existing = openat(dir, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if existing >= 0 {
            let handle = FileHandle(fileDescriptor: existing, closeOnDealloc: true)
            defer { try? handle.close() }
            guard fstat(existing, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                  info.st_nlink == 1, info.st_size == data.count,
                  try handle.read(upToCount: data.count + 1) == data else { throw CocoaError(.fileReadCorruptFile) }
        } else {
            guard errno == ENOENT else { throw CocoaError(.fileWriteNoPermission) }
            // Only publish complete content. Interrupted writes leave the target absent.
            let temporaryName = UUID().uuidString
            let fd = openat(dir, temporaryName, O_WRONLY | O_EXCL | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close(); unlinkat(dir, temporaryName, 0) }
            try handle.write(contentsOf: data); try handle.synchronize()
            guard renameatx_np(dir, temporaryName, dir, name, UInt32(RENAME_EXCL)) == 0 else { throw CocoaError(.fileWriteUnknown) }
        }
        return Launch(cli: cli, patch: patch)
    }
}
