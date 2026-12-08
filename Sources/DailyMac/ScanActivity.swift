import Darwin
import Foundation

struct CompletedSpaceScan: Codable, Identifiable {
    let id: UUID
    let date: Date
    let locations: Int
    let bytes: Int64
    let partial: Bool
}

struct ScanActivityStore {
    let directory: URL

    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        directory = home.resolvingSymlinksInPath().appendingPathComponent("Library/Application Support/Luma/Activity")
    }

    private var file: URL { directory.appendingPathComponent("scans.json") }

    func read() throws -> [CompletedSpaceScan] {
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path else {
            throw CocoaError(.fileReadNoPermission)
        }
        let fd = open(file.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        if fd < 0 && errno == ENOENT { return [] }
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
              info.st_size <= 128 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let data = try handle.read(upToCount: 128 * 1024 + 1) ?? Data()
        return try JSONDecoder().decode([CompletedSpaceScan].self, from: data)
    }

    func append(_ scan: CompletedSpaceScan) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_uid == getuid(), info.st_mode & 0o077 == 0,
              flock(fd, LOCK_EX) == 0 else { throw CocoaError(.fileWriteNoPermission) }
        var rows = try read().filter { $0.id != scan.id }
        rows.append(scan)
        rows.sort { $0.date > $1.date }
        try JSONEncoder().encode(Array(rows.prefix(90))).write(to: file, options: .atomic)
    }
}
