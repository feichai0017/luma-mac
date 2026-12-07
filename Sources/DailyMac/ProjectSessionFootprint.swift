import Darwin
import Foundation

enum ProjectSessionFootprint {
    struct FileID: Hashable {
        let device: dev_t
        let inode: ino_t
        init(_ info: stat) { device = info.st_dev; inode = info.st_ino }
    }
    struct Row: Identifiable {
        let id: String
        let client: String
        let cwd: String
        var referenced: [String] = []
    }
    struct Report {
        var rows: [Row] = []
        var allocated: Int64 = 0
        var referencedBytes: Int64 = 0
        var files = 0
        var transcriptBytes: Int64 = 0
        var partial = false
    }

    static func inspect(root: URL, locations: [String], home: URL = FileManager.default.homeDirectoryForCurrentUser,
                        environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Report {
        let root = root.standardizedFileURL.resolvingSymlinksInPath()
        let rootFD = open(root.path, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard rootFD >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(rootFD) }
        var report = Report(), paths: [String: FileID] = [:], sizes: [FileID: Int64] = [:]
        let deadline = ProcessInfo.processInfo.systemUptime + 8
        var visits = 0
        func exhausted() -> Bool { visits >= 40_000 || ProcessInfo.processInfo.systemUptime >= deadline || Task.isCancelled }
        func walk(_ directory: Int32, _ leaf: String, relative: String, depth: Int) {
            guard !exhausted(), depth < 40 else { report.partial = true; return }
            visits += 1
            var info = stat()
            guard fstatat(directory, leaf, &info, AT_SYMLINK_NOFOLLOW) == 0 else { report.partial = true; return }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                let id = FileID(info)
                sizes[id] = Int64(info.st_blocks) * 512
                paths[relative] = id
            case S_IFDIR:
                let fd = openat(directory, leaf, O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
                guard fd >= 0 else { report.partial = true; return }
                guard let entries = fdopendir(fd) else { close(fd); report.partial = true; return }
                defer { closedir(entries) }
                while true {
                    if exhausted() { report.partial = true; break }
                    errno = 0
                    guard let entry = readdir(entries) else { if errno != 0 { report.partial = true }; break }
                    let child = withUnsafePointer(to: &entry.pointee.d_name) { pointer in
                        pointer.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(validatingUTF8: $0) }
                    }
                    guard let child, child != ".", child != ".." else { continue }
                    walk(fd, child, relative: relative + "/" + child, depth: depth + 1)
                }
            default: break
            }
        }
        for relative in Set(locations).sorted() {
            try Task.checkCancellation()
            let parts = relative.components(separatedBy: "/")
            guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("\0") }), let leaf = parts.last else { report.partial = true; continue }
            var fd = dup(rootFD)
            guard fd >= 0 else { report.partial = true; continue }
            for part in parts.dropLast() {
                let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                close(fd); fd = next
                if fd < 0 { break }
            }
            if fd >= 0 { walk(fd, leaf, relative: relative, depth: 0); close(fd) }
            else { report.partial = true }
        }
        report.files = sizes.count
        report.allocated = sizes.values.reduce(0, +)
        let index = SessionLibrary.scan(home: home)
        report.partial = report.partial || index.limited || index.inaccessible
        var seenLogs = Set<FileID>(), referenced = Set<FileID>()
        func belongs(_ path: URL) -> Bool {
            let path = path.resolvingSymlinksInPath().standardizedFileURL.path
            return path == root.path || path.hasPrefix(root.path + "/")
        }
        func references(_ entries: [String], cwd: URL) -> Set<String> {
            var found = Set<String>()
            for entry in entries {
                for line in entry.components(separatedBy: "\n") {
                    if let delimiter = line.firstIndex(of: "　") {
                        let record = String(line[line.index(after: delimiter)...])
                        let json = (try? JSONSerialization.jsonObject(with: Data(record.utf8))) as? [String: Any]
                        for key in ["file_path", "filePath", "path", "filename", "notebook_path"] {
                            if let path = json?[key] as? String { match(path) }
                        }
                    }
                    for prefix in ["*** Update File: ", "*** Add File: ", "*** Delete File: ", "*** Move to: "] where line.hasPrefix(prefix) {
                        match(String(line.dropFirst(prefix.count)))
                    }
                }
            }
            func match(_ path: String) {
                let url = URL(fileURLWithPath: path, relativeTo: cwd).standardizedFileURL
                let prefix = root.path + "/"
                guard url.path.hasPrefix(prefix) else { return }
                let relative = String(url.path.dropFirst(prefix.count))
                if let id = paths[relative] { found.insert(relative); referenced.insert(id) }
            }
            return found
        }
        for session in index.rows {
            try Task.checkCancellation()
            if exhausted() { report.partial = true; break }
            guard let cwd = try? SessionLibrary.directory(session, home: home), belongs(cwd) else { continue }
            var row = Row(id: session.id, client: session.source.rawValue, cwd: cwd.path)
            if let (file, _) = try? SessionLibrary.opened(session, home: home) {
                var info = stat()
                if fstat(file.fileDescriptor, &info) == 0, seenLogs.insert(FileID(info)).inserted {
                    report.transcriptBytes += Int64(info.st_blocks) * 512
                }
            }
            var cursor: SessionLibrary.Cursor? = .init(), hits = Set<String>()
            while !paths.isEmpty, let from = cursor {
                if exhausted() || from.offset >= 8 * 1024 * 1024 { report.partial = true; break }
                guard let page = try? SessionLibrary.page(session, from: from, home: home, scope: .arguments) else { report.partial = true; break }
                hits.formUnion(references(page.messages, cwd: cwd)); cursor = page.next
                if page.omitted > 0 { report.partial = true }
            }
            row.referenced = hits.sorted()
            report.rows.append(row)
        }
        do {
            let index = try OpenCodeSessions.scan(home: home, environment: environment)
            report.partial = report.partial || index.limited
            for session in index.rows where belongs(URL(fileURLWithPath: session.directory, isDirectory: true)) {
                let cwd = URL(fileURLWithPath: session.directory, isDirectory: true)
                var row = Row(id: session.id, client: "OpenCode", cwd: cwd.path), hits = Set<String>()
                if !paths.isEmpty {
                    for number in 0..<32 {
                        try Task.checkCancellation()
                        if exhausted() { report.partial = true; break }
                        let page = try OpenCodeSessions.page(id: session.id, number: number, home: home, environment: environment, field: .arguments)
                        let arguments = page.messages.map { $0.hasPrefix("OpenCode　") ? String($0.dropFirst("OpenCode　".count)) : $0 }
                        hits.formUnion(references(arguments, cwd: cwd))
                        if !page.more { break }
                        if number == 31 { report.partial = true }
                    }
                }
                row.referenced = hits.sorted(); report.rows.append(row)
            }
        } catch OpenCodeDatabase.ReadError.missing {} catch is CancellationError { throw CancellationError() } catch { report.partial = true }
        report.referencedBytes = referenced.compactMap { sizes[$0] }.reduce(0, +)
        return report
    }
}
