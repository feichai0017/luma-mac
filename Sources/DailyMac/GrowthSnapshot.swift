import Darwin
import Foundation

struct GrowthScope: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case project, agent }
    let kind: Kind
    let key: String
    var id: String { kind.rawValue + ":" + key }
    var title: String {
        switch kind {
        case .project: return URL(fileURLWithPath: key).lastPathComponent
        case .agent: return AgentProductRule.all.first { $0.id == key }?.name ?? key
        }
    }
    func root(home: URL) -> URL { kind == .project ? URL(fileURLWithPath: key) : home }
}

struct GrowthFile: Codable, Identifiable {
    let path: String
    let bytes: Int64
    var id: String { path }
    static func larger(_ left: Self, _ right: Self) -> Bool {
        if left.bytes != right.bytes { return left.bytes > right.bytes }
        return left.path < right.path
    }
}

struct GrowthSample: Codable {
    var time: Date
    var rootIdentity = ""
    var bytes: Int64 = 0
    var fileCount = 0
    var complete = true
    var foundRoot = false
    var groups = [GrowthFile]()
    var files = [GrowthFile]()
    var omittedGroups = false
    var omittedFiles = false
}

enum GrowthScanner {
    // Physical blocks of regular files. A directory file descriptor anchors every descent.
    static func sample(_ scope: GrowthScope, home: URL, now: Date = Date(),
                       maxEntries: Int = 300_000, seconds: Double = 9) throws -> GrowthSample {
        var sample = GrowthSample(time: now)
        let base = scope.root(home: home)
        let fd = open(base.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { sample.complete = false; return sample }
        defer { close(fd) }
        var baseStat = stat()
        guard fstat(fd, &baseStat) == 0 else { sample.complete = false; return sample }
        sample.rootIdentity = "\(baseStat.st_dev)/\(baseStat.st_ino)"
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        var entries = 0
        var groups = [String: Int64]()
        var files = [GrowthFile]()
        var shared = [ino_t: (path: String, group: String, bytes: Int64)]()
        let detailLimit = 48

        func check() throws -> Bool {
            try Task.checkCancellation()
            if entries >= maxEntries || ProcessInfo.processInfo.systemUptime > deadline {
                sample.complete = false
                return false
            }
            return true
        }
        func trimFiles() {
            if files.count > detailLimit {
                files.sort(by: GrowthFile.larger)
                files.removeLast(files.count - detailLimit)
                sample.omittedFiles = true
            }
        }
        func count(_ path: String, group: String, bytes: Int64) {
            sample.bytes += bytes
            sample.fileCount += 1
            groups[group, default: 0] += bytes
            if bytes > 0 {
                files.append(.init(path: path, bytes: bytes))
                if files.count >= detailLimit * 8 { trimFiles() }
            }
        }
        func walk(_ parent: Int32, name: String, relative: String, group: String, depth: Int, optional: Bool = false) throws {
            guard try check() else { return }
            entries += 1
            var info = stat()
            guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                if !(optional && errno == ENOENT) { sample.complete = false }
                return
            }
            guard info.st_dev == baseStat.st_dev, info.st_flags & 0x40000000 == 0 else { return }
            if optional { sample.foundRoot = true }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                let bytes = Int64(info.st_blocks) * 512
                // Assign a shared inode to its lexicographically first path, regardless of enumeration order.
                if info.st_nlink > 1 {
                    if shared[info.st_ino] == nil || relative < shared[info.st_ino]!.path {
                        shared[info.st_ino] = (relative, group, bytes)
                    }
                } else { count(relative, group: group, bytes: bytes) }
            case S_IFDIR:
                guard depth < 80 else { sample.complete = false; return }
                let child = openat(parent, name, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard child >= 0 else { sample.complete = false; return }
                var opened = stat()
                guard fstat(child, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino,
                      let directory = fdopendir(child) else { close(child); sample.complete = false; return }
                defer { closedir(directory) }
                while try check() {
                    errno = 0
                    guard let next = readdir(directory) else { if errno != 0 { sample.complete = false }; break }
                    let leaf = withUnsafePointer(to: &next.pointee.d_name) { ptr in
                        ptr.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(validatingUTF8: $0) }
                    }
                    guard let leaf else { sample.complete = false; continue }
                    guard leaf != ".", leaf != ".." else { continue }
                    try walk(child, name: leaf, relative: relative.isEmpty ? leaf : relative + "/" + leaf,
                             group: group.isEmpty ? leaf : group, depth: depth + 1)
                }
            default: break
            }
        }
        switch scope.kind {
        case .project:
            sample.foundRoot = true
            try walk(fd, name: ".", relative: "", group: "", depth: 0)
        case .agent:
            guard let product = AgentProductRule.all.first(where: { $0.id == scope.key }) else {
                sample.complete = false
                return sample
            }
            for path in Set(product.home.map(\.path)).sorted() {
                let parts = path.split(separator: "/").map(String.init)
                guard let leaf = parts.last else { continue }
                var parent = dup(fd)
                guard parent >= 0 else { sample.complete = false; continue }
                for part in parts.dropLast() {
                    let child = openat(parent, part, O_RDONLY | O_NOFOLLOW | O_DIRECTORY | O_CLOEXEC)
                    let error = errno
                    close(parent)
                    parent = child
                    if child < 0 {
                        if error != ENOENT { sample.complete = false }
                        break
                    }
                }
                if parent >= 0 {
                    defer { close(parent) }
                    try walk(parent, name: leaf, relative: path, group: path, depth: 0, optional: true)
                }
            }
        }
        try Task.checkCancellation()
        for file in shared.values { count(file.path, group: file.group, bytes: file.bytes) }
        trimFiles()
        sample.files = files.sorted(by: GrowthFile.larger)
        let buckets: [GrowthFile] = groups.map { GrowthFile(path: $0.key, bytes: $0.value) }
        let sorted = buckets.sorted(by: GrowthFile.larger)
        sample.groups = Array(sorted.prefix(detailLimit))
        sample.omittedGroups = sorted.count > detailLimit
        return sample
    }
}
