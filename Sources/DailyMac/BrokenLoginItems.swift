import CryptoKit
import Darwin
import Foundation

struct BrokenLoginItems {
    enum Status: String { case missing = "目标已缺失", exists = "目标存在", unknown = "无法判定" }
    struct Identity: Equatable {
        let device: dev_t, inode: ino_t, birth: Int, nanos: Int
        init(_ s: stat) { device = s.st_dev; inode = s.st_ino; birth = s.st_birthtimespec.tv_sec; nanos = s.st_birthtimespec.tv_nsec }
    }
    struct Row: Identifiable {
        var id: String { file }
        let file: String
        var label: String = ""
        var target: String?
        var status: Status = .unknown
        var reason: String = ""
        fileprivate var parent: Identity?
        fileprivate var identity: Identity?
        fileprivate var digest: Data?
    }
    struct Result { let rows: [Row]; let partial: Bool }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }
    private let home: URL
    var folder: URL { home.appending(path: "Library/LaunchAgents") }
    init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home.standardizedFileURL }
    private let changed = Failure("启动项或其目标已经变化，保留文件并重新扫描。")
    private func dir() throws -> Int32? {
        var fd = open(home.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Failure("无法打开本机用户目录。") }
        for part in ["Library", "LaunchAgents"] {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC), why = errno
            close(fd)
            if next < 0, why == ENOENT { return nil }
            var info = stat()
            guard next >= 0 else { throw Failure("用户启动项目录不可读或为符号链接。") }
            guard fstat(next, &info) == 0, info.st_uid == getuid() else { close(next); throw Failure("仅支持当前用户拥有的启动项目录。") }
            fd = next
        }
        return fd
    }
    private func fileName(_ name: String) -> Bool {
        name.utf8.count <= 255 && !name.hasPrefix(".") && !name.contains("/") && !name.utf8.contains(0) && name.lowercased().hasSuffix(".plist")
    }

    func scan() throws -> Result {
        guard let fd = try dir() else { return Result(rows: [], partial: false) }
        guard let listing = fdopendir(fd) else { close(fd); throw Failure("无法列出启动项。") }
        defer { closedir(listing) }
        var rows = [Row](), partial = false
        while true {
            errno = 0
            guard let entry = readdir(listing) else { partial = errno != 0; break }
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(bytes: $0.prefix(while: { $0 != 0 }), encoding: .utf8) }
            guard let name, fileName(name) else { continue }
            if rows.count == 1024 { partial = true; break }
            rows.append(inspect(fd, name: name))
        }
        return Result(rows: rows.sorted { a,b in
            if (a.status == .missing) != (b.status == .missing) { return a.status == .missing }
            return a.file.localizedStandardCompare(b.file) == .orderedAscending
        }, partial: partial)
    }

    private func inspect(_ parent: Int32, name: String) -> Row {
        var row = Row(file: name), root = stat()
        guard fileName(name), fstat(parent, &root) == 0 else { row.reason = "路径不可读"; return row }
        row.parent = Identity(root)
        let fd = openat(parent, name, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { row.reason = "链接或无法打开的文件"; return row }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var statBefore = stat(), statAfter = stat()
        let maximum = 1_048_576
        guard fstat(fd, &statBefore) == 0, statBefore.st_mode & S_IFMT == S_IFREG,
              statBefore.st_uid == getuid(), statBefore.st_nlink == 1, statBefore.st_size > 0,
              statBefore.st_size <= maximum else { row.reason = "仅审阅当前用户拥有的单链接普通 plist（最多 1 MiB）"; return row }
        guard let bytes = try? handle.read(upToCount: maximum + 1), bytes.count == statBefore.st_size,
              fstat(fd, &statAfter) == 0, statAfter.st_mtimespec.tv_sec == statBefore.st_mtimespec.tv_sec,
              statAfter.st_mtimespec.tv_nsec == statBefore.st_mtimespec.tv_nsec,
              let object = (try? PropertyListSerialization.propertyList(from: bytes, format: nil)) as? [String: Any],
              let label = object["Label"] as? String, !label.isEmpty, label.utf8.count <= 512,
              label.rangeOfCharacter(from: .controlCharacters) == nil else { row.reason = "无法解析稳定、含 Label 的 plist"; return row }
        row.label = label
        guard !label.lowercased().hasPrefix("com.apple."), !name.lowercased().hasPrefix("com.apple.") else { row.reason = "Apple 启动项"; return row }
        guard object["RootDirectory"] == nil, object["BundleProgram"] == nil,
              object["EnableGlobbing"] as? Bool != true else { row.reason = "目标取决于启动环境或应用包"; return row }
        let args = object["ProgramArguments"] as? [String]
        let program = object["Program"] as? String ?? args?.first
        guard !(object["Program"] != nil && !(object["Program"] is String)),
              !(object["ProgramArguments"] != nil && args == nil),
              let program, !program.isEmpty, program.utf8.count < Int(PATH_MAX), program.rangeOfCharacter(from: .controlCharacters) == nil else {
            row.reason = "无法识别可执行文件设置"; return row
        }
        row.target = program
        (row.status, row.reason) = Self.assess(program)
        row.identity = Identity(statBefore); row.digest = Data(SHA256.hash(data: bytes))
        return row
    }

    private static func assess(_ program: String) -> (Status, String) {
        guard program.hasPrefix("/"), !program.hasPrefix("//"), !program.hasSuffix("/"),
              !program.contains("$"), !program.contains("~") else { return (.unknown, "使用 PATH、变量或间接路径") }
        let parts = program.split(separator: "/").map(String.init)
        guard let leaf = parts.last, !parts.contains("."), !parts.contains(".."),
              !["Volumes","Network","net","home","dev"].contains(parts.first),
              !program.hasPrefix("/System/Volumes/") else { return (.unknown, "目标可能依赖挂载卷或另一处路径") }
        let launcher = leaf.lowercased()
        if ["sh","bash","zsh","csh","tcsh","fish","dash","env","open","osascript","node","ruby","perl","java","xcrun","launchctl","arch","swift","exec","php","pwsh","deno","bun"].contains(launcher)
            || launcher.hasPrefix("python") {
            return (.unknown, "解释器或启动器的参数决定实际任务")
        }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return (.unknown, "无法核对本地路径") }
        defer { close(fd) }
        for (i, piece) in parts.enumerated() {
            var volume = statfs()
            guard fstatfs(fd, &volume) == 0, volume.f_flags & UInt32(MNT_LOCAL) != 0,
                  volume.f_flags & UInt32(MNT_AUTOMOUNTED) == 0 else { return (.unknown, "目标依赖外部文件系统") }
            if i == parts.count - 1 {
                var info = stat()
                if fstatat(fd, piece, &info, AT_SYMLINK_NOFOLLOW) < 0 {
                    return errno == ENOENT ? (.missing, "本地绝对路径不存在") : (.unknown, "无法读取目标属性")
                }
                return info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o111 != 0
                    ? (.exists, "找到可执行普通文件") : (.unknown, "目标为链接、目录或不可执行文件")
            }
            let next = openat(fd, piece, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            if next < 0 { return errno == ENOENT ? (.missing, "本地目标的上级目录已不存在") : (.unknown, "路径含链接或无法完整核对") }
            close(fd); fd = next
        }
        return (.unknown, "无法核对目标")
    }

    private func same(_ a: Row, _ b: Row) -> Bool {
        a.status == .missing && b.status == .missing && a.identity != nil && a.identity == b.identity &&
        a.digest == b.digest && a.file == b.file && a.target == b.target && a.parent == b.parent
    }

    /// Pass an inode-backed file reference to Finder's Trash API. The Swift URL overlay
    /// resolves such references eagerly; AgentArtifactScanner preserves the NSURL.
    func trash(_ approved: Row, mover: (NSURL) throws -> URL? = AgentArtifactScanner.trashDestination) throws -> URL? {
        guard approved.status == .missing, fileName(approved.file) else { throw changed }
        let path = folder.appendingPathComponent(approved.file)
        guard let reference = CFURLCreateFileReferenceURL(nil, path as CFURL, nil)?.takeRetainedValue(),
              (CFURLGetString(reference) as String).hasPrefix("file:///.file/id=") else { throw changed }
        func verify() -> Bool {
            guard let src = try? dir() else { return false }
            defer { close(src) }
            guard same(inspect(src, name: approved.file), approved),
                  let resolved = CFURLCreateFilePathURL(nil, reference, nil)?.takeRetainedValue() else { return false }
            return (resolved as URL).standardizedFileURL.path == path.standardizedFileURL.path
        }
        guard verify() else { throw changed }
        var issue: NSError?
        var outcome: Swift.Result<URL?, Error> = .failure(changed)
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: path, options: .forMoving, error: &issue) { _ in
            guard let current = try? dir() else { return }
            defer { close(current) }
            let locked = openat(current, approved.file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | O_EXLOCK)
            guard locked >= 0 else { return }
            defer { close(locked) }
            var info = stat()
            guard fstat(locked, &info) == 0, info.st_nlink == 1, Identity(info) == approved.identity, verify() else { return }
            outcome = Swift.Result { try mover(reference as NSURL) }
        }
        if let issue { throw issue }
        return try outcome.get()
    }
}
