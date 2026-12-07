import Darwin
import Foundation

struct LocalSession: Identifiable, Sendable {
    enum Source: String { case codex = "Codex", claude = "Claude Code" }
    let source: Source
    let uuid: UUID
    let path: URL
    let modified: Date
    let archived: Bool
    var id: String { source.rawValue + uuid.uuidString }
    var command: String { (source == .codex ? "codex resume " : "claude --resume ") + uuid.uuidString.lowercased() }
    var project: String { source == .claude ? path.deletingLastPathComponent().lastPathComponent : "" }
}

struct SessionIndex {
    var rows: [LocalSession] = []
    var limited = false
    var inaccessible = false
    var inspectedEntries = 0
}

enum SessionLibrary {
    static func paths(home: URL) -> [(LocalSession.Source, URL, Bool)] {
        [(.codex, home.appending(path: ".codex/sessions"), false),
         (.codex, home.appending(path: ".codex/archived_sessions"), true),
         (.claude, home.appending(path: ".claude/projects"), false)]
    }

    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> SessionIndex {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey, .contentModificationDateKey]
        let requestedKeys = Set(keys)
        var index = SessionIndex()
        var rows: [String: LocalSession] = [:]
        for (source, root, archived) in paths(home: home) {
            guard root.resolvingSymlinksInPath().standardizedFileURL.path == home.resolvingSymlinksInPath().appending(path: String(root.path.dropFirst(home.path.count)).trimmingCharacters(in: CharacterSet(charactersIn:"/"))).standardizedFileURL.path else { continue }
            guard fm.fileExists(atPath: root.path) else { continue }
            var hadError = false
            guard let entries = fm.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _,_ in hadError = true; return true }) else { index.inaccessible = true; continue }
            let deadline = DispatchTime.now().uptimeNanoseconds + 600_000_000
            var visits = 0
            for case let file as URL in entries {
                if Task.isCancelled { return index }
                visits += 1
                if visits > 15_000 || (visits % 16 == 0 && DispatchTime.now().uptimeNanoseconds > deadline) { index.limited = true; break }
                guard let values = try? file.resourceValues(forKeys: requestedKeys) else { hadError = true; continue }
                if values.isSymbolicLink == true || (values.isDirectory == true && (entries.level >= 6 || file.lastPathComponent == "subagents")) { entries.skipDescendants(); continue }
                guard values.isRegularFile == true, file.pathExtension == "jsonl" else { continue }
                let stem = file.deletingPathExtension().lastPathComponent
                if source == .codex && !stem.hasPrefix("rollout-") { continue }
                guard let uuid = UUID(uuidString: source == .codex ? String(stem.suffix(36)) : stem) else { continue }
                let row = LocalSession(source: source, uuid: uuid, path: file, modified: values.contentModificationDate ?? .distantPast, archived: archived)
                if rows[row.id].map({ $0.modified >= row.modified }) != true { rows[row.id] = row }
            }
            index.inspectedEntries += visits
            index.inaccessible = index.inaccessible || hadError
        }
        let sorted = rows.values.sorted { $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified }
        index.rows = Array(sorted.prefix(1000))
        index.limited = index.limited || sorted.count > index.rows.count
        return index
    }

    // Follow only the selected file under its original agent directory. All components after
    // the home directory are opened relative to held descriptors, rejecting symbolic links.
    static func opened(_ row: LocalSession, home: URL) throws -> (FileHandle, Int64) {
        guard let (_,root,_) = paths(home: home).first(where: { $0.0 == row.source && $0.2 == row.archived }),
              row.path.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/") else { throw CocoaError(.fileReadNoPermission) }
        let parts = row.path.standardizedFileURL.pathComponents.dropFirst(home.standardizedFileURL.pathComponents.count)
        var fd = open(home.path,O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw CocoaError(.fileReadNoPermission) }
        for (i,part) in parts.enumerated() {
            let child = openat(fd, part, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (i == parts.count - 1 ? 0 : O_DIRECTORY))
            close(fd)
            guard child >= 0 else { throw CocoaError(.fileReadNoPermission) }
            fd = child
        }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var status = stat()
        guard fstat(fd,&status) == 0, status.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadNoPermission) }
        return (handle,status.st_size)
    }

    static func directory(_ row: LocalSession, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL? {
        let (handle,_) = try opened(row, home:home)
        guard let prefix = try handle.read(upToCount: 256 * 1024) else { return nil }
        for line in prefix.split(separator:10).prefix(40) {
            guard let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String:Any] else { continue }
            let raw = (obj["cwd"] as? String) ?? ((obj["payload"] as? [String:Any])?["cwd"] as? String)
            if let raw, raw.hasPrefix("/"), !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) {
                let url = URL(fileURLWithPath:raw,isDirectory:true)
                if (try? url.resourceValues(forKeys:[.isDirectoryKey]).isDirectory) == true { return url }
            }
        }
        return nil
    }

    static func preview(_ row: LocalSession, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> [String] {
        let (handle,bytes) = try opened(row,home:home)
        let cap = 1024 * 1024
        let offset = max(0,bytes - Int64(cap))
        try handle.seek(toOffset:UInt64(offset))
        guard let tail = try handle.read(upToCount:cap) else { return [] }
        var lines = tail.split(separator:10,omittingEmptySubsequences:false)[...]
        if offset > 0 { lines = lines.dropFirst() }
        var messages: [String] = []
        for line in lines.reversed() where !line.isEmpty && line.count <= 256 * 1024 {
            guard !Task.isCancelled else { throw CancellationError() }
            if let message = message(from:line,source:row.source) {
                messages.append(String(message.prefix(1600)))
                if messages.count >= 24 { break }
            }
        }
        return Array(messages.reversed())
    }

    private static func message(from data: Data, source: LocalSession.Source) -> String? {
        guard let object = (try? JSONSerialization.jsonObject(with:data)) as? [String:Any] else { return nil }
        let body: [String:Any]
        if source == .codex, object["type"] as? String == "response_item",
           let payload = object["payload"] as? [String:Any], payload["type"] as? String == "message" { body = payload }
        else if source == .claude, let record = object["message"] as? [String:Any] { body = record }
        else { return nil }
        guard let role = body["role"] as? String, role == "user" || role == "assistant" else { return nil }
        let blocks = body["content"] as? [[String:Any]] ?? []
        let text = body["content"] as? String ?? blocks.filter {
            ["text","input_text","output_text"].contains($0["type"] as? String ?? "")
        }.compactMap { $0["text"] as? String }.joined(separator:"\n")
        guard !text.isEmpty else { return nil }
        return (role == "user" ? "你　" : source.rawValue+"　") + text
    }

    struct Cursor: Hashable { var offset: UInt64 = 0; var skippingLongLine = false }
    struct Page {
        var messages: [String] = []
        var next: Cursor?
        var omitted = 0
    }

    // A selected transcript is paged by stable byte offsets, with bounded buffers even
    // for a damaged log containing an extremely long line. No conversation is indexed on disk.
    static func page(_ row:LocalSession, from cursor:Cursor, home:URL = FileManager.default.homeDirectoryForCurrentUser) throws -> Page {
        let (file,size) = try opened(row,home:home)
        defer { try? file.close() }
        guard cursor.offset <= UInt64(size) else { throw CocoaError(.fileReadCorruptFile) }
        try file.seek(toOffset:cursor.offset)
        var page = Page(), offset = cursor.offset, line = Data(), skipping = cursor.skippingLongLine, displayed = 0
        let maxRecord = 1024*1024
        while offset < UInt64(size) {
            try Task.checkCancellation()
            guard let block = try file.read(upToCount:Int(min(65536,UInt64(size)-offset))), !block.isEmpty else { break }
            var start = block.startIndex
            while start < block.endIndex {
                let end = block[start...].firstIndex(of:10)
                let part = block[start..<(end ?? block.endIndex)]
                offset += UInt64(part.count + (end == nil ? 0 : 1))
                if !skipping && part.count <= maxRecord-line.count { line.append(contentsOf:part) }
                else if !skipping { line.removeAll(); skipping = true; page.omitted += 1 }
                let complete = end != nil || offset == UInt64(size)
                if complete {
                    if !skipping, let message = message(from:line,source:row.source) {
                        displayed += message.utf8.count
                        page.messages.append(message)
                    }
                    line.removeAll(keepingCapacity:true); skipping = false
                }
                if offset < UInt64(size), (complete || skipping),
                   (page.messages.count >= 32 || displayed >= 128*1024 || offset-cursor.offset >= 4*1024*1024) {
                    page.next = Cursor(offset:offset,skippingLongLine:skipping)
                    return page
                }
                guard let end else { break }
                start = block.index(after:end)
            }
        }
        return page
    }

}

enum SessionTerminal {
    static func shellQuoted(_ value:String) -> String {
        "'" + value.replacingOccurrences(of:"'",with:"'\\''") + "'"
    }
    static func launch(row: LocalSession, directory: URL?) async -> Bool {
        let command = (directory.map { "cd -- " + shellQuoted($0.path) + " && " } ?? "") + row.command
        return await launch(command:command)
    }
    static func launch(command:String) async -> Bool {
        return await Task.detached(priority:.userInitiated) {
            let script = """
            on run argv
                tell application "Terminal"
                    activate
                    do script (item 1 of argv)
                end tell
            end run
            """
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath:"/usr/bin/osascript")
            proc.arguments = ["-e",script,"--",command]
            proc.standardOutput = FileHandle.nullDevice; proc.standardError = FileHandle.nullDevice
            do { try proc.run(); proc.waitUntilExit(); return proc.terminationStatus == 0 } catch { return false }
        }.value
    }
}
