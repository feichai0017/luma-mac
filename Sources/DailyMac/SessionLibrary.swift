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

enum SessionSearchScope: String, CaseIterable {
    case conversation = "对话正文", arguments = "工具参数", errors = "错误信息"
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
        guard let path = try recordedDirectory(row, home: home) else { return nil }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        return (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true ? directory : nil
    }

    static func recordedDirectory(_ row: LocalSession, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> String? {
        let (handle, _) = try opened(row, home: home)
        defer { try? handle.close() }
        var remaining = 256 * 1024, inspected = 0, buffer = Data()
        while remaining > 0 && inspected < 40 {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: min(remaining, 8192)) ?? Data()
            remaining -= chunk.count
            buffer.append(chunk)
            while inspected < 40 {
                let newline = buffer.firstIndex(of: 10)
                guard newline != nil || (chunk.isEmpty && !buffer.isEmpty) else { break }
                let end = newline ?? buffer.endIndex
                let line = buffer[buffer.startIndex..<end]
                inspected += 1
                if let obj = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] {
                    let raw = (obj["cwd"] as? String) ?? ((obj["payload"] as? [String: Any])?["cwd"] as? String)
                    if let raw, raw.hasPrefix("/"), raw.utf8.count < 4096,
                       !raw.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { return raw }
                }
                buffer.removeSubrange(buffer.startIndex..<(newline.map { buffer.index(after: $0) } ?? end))
            }
            if chunk.isEmpty { break }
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
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return message(in: object, source: source)
    }
    private static func message(in object: [String: Any], source: LocalSession.Source) -> String? {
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

    private static func render(_ value: Any?) -> String? {
        if let string = value as? String { return string }
        guard let value, JSONSerialization.isValidJSONObject(value),
              let bytes = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes]) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    static func record(_ object: [String: Any], source: LocalSession.Source, scope: SessionSearchScope) -> String? {
        if scope == .conversation { return message(in: object, source: source) }
        if source == .codex {
            guard let body = object["payload"] as? [String: Any], let type = body["type"] as? String else { return nil }
            if scope == .arguments, object["type"] as? String == "response_item",
               ["function_call", "custom_tool_call"].contains(type), let value = render(body["arguments"] ?? body["input"]) {
                return (body["name"] as? String ?? "工具") + "　" + value
            }
            guard scope == .errors else { return nil }
            if type == "error" || type == "stream_error" { return render(body["message"] ?? body["error"]) }
            if type == "exec_command_end", let exit = body["exit_code"] as? Int, exit != 0 {
                return "exit \(exit)　" + (render(body["stderr"] ?? body["aggregated_output"]) ?? "")
            }
            if type == "mcp_tool_call_end", let result = body["result"] as? [String: Any] { return render(result["Err"]) }
        } else {
            if scope == .errors, object["type"] as? String == "system", object["subtype"] as? String == "api_error" {
                return render(object["error"])
            }
            guard let body = object["message"] as? [String: Any], let blocks = body["content"] as? [[String: Any]] else { return nil }
            let hits: [String] = blocks.compactMap { block in
                if scope == .arguments, block["type"] as? String == "tool_use", let input = render(block["input"]) {
                    return (block["name"] as? String ?? "工具") + "　" + input
                }
                if scope == .errors, block["type"] as? String == "tool_result", block["is_error"] as? Bool == true {
                    return render(block["content"])
                }
                return nil
            }
            if !hits.isEmpty { return hits.joined(separator: "\n") }
        }
        return nil
    }

    static func activity(_ row: LocalSession, home: URL = FileManager.default.homeDirectoryForCurrentUser, now: Date = Date()) throws -> String {
        let (file, size) = try opened(row, home: home)
        let cap = 512 * 1024, offset = max(0, size - Int64(cap))
        try file.seek(toOffset: UInt64(offset))
        guard let bytes = try file.read(upToCount: cap) else { return "未知" }
        let lines = bytes.split(separator: 10).dropFirst(offset > 0 ? 1 : 0)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let secondsFormatter = ISO8601DateFormatter()
        for line in lines.reversed() {
            try Task.checkCancellation()
            guard let object = (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any] else { continue }
            var state: String?
            if row.source == .codex, let body = object["payload"] as? [String: Any], let kind = body["type"] as? String {
                switch kind {
                case "turn_complete", "task_complete", "turn_aborted": state = "已结束"
                case "task_started", "turn_started", "exec_command_begin", "function_call_output": state = "运行中"
                case "function_call", "custom_tool_call":
                    state = (body["name"] as? String)?.hasSuffix("request_user_input") == true ? "等待输入" : "运行中"
                default: break
                }
            } else if row.source == .claude, let body = object["message"] as? [String: Any] {
                let blocks = body["content"] as? [[String: Any]] ?? []
                if ["end_turn", "stop_sequence", "max_tokens"].contains(body["stop_reason"] as? String ?? "") { state = "已结束" }
                else if blocks.contains(where: { $0["type"] as? String == "tool_use" && $0["name"] as? String == "AskUserQuestion" }) { state = "等待输入" }
                else if blocks.contains(where: { ["tool_use","tool_result"].contains($0["type"] as? String ?? "") }) { state = "运行中" }
            }
            guard let state else { continue }
            if state == "已结束" { return state }
            guard let stamp = object["timestamp"] as? String, let date = formatter.date(from: stamp) ?? secondsFormatter.date(from: stamp),
                  (0...300).contains(now.timeIntervalSince(date)) else { return "未知（活动记录过期）" }
            return state
        }
        return "未知"
    }

    struct Cursor: Hashable { var offset: UInt64 = 0; var skippingLongLine = false }
    struct Page {
        var messages: [String] = []
        var next: Cursor?
        var omitted = 0
    }

    // A selected transcript is paged by stable byte offsets, with bounded buffers even
    // for a damaged log containing an extremely long line. This reader does not require a persistent index.
    static func page(_ row:LocalSession, from cursor:Cursor, home:URL = FileManager.default.homeDirectoryForCurrentUser, scope: SessionSearchScope = .conversation) throws -> Page {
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
                    if !skipping && !line.isEmpty {
                        if let object = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] {
                            if let message = record(object, source: row.source, scope: scope) {
                                displayed += message.utf8.count
                                page.messages.append(message)
                            }
                        } else { page.omitted += 1 }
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
