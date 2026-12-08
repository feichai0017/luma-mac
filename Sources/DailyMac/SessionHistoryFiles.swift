import CryptoKit
import Darwin
import Foundation

enum HistoryFiles {
    static let maxRecord = 16 * 1024 * 1024
    struct Root { let url: URL; let source: LocalSession.Source; let archived: Bool }
    struct Profile:Decodable,Hashable {
        let id:UUID
        let provider:String
        let source:String
        static func registered(_ defaults:UserDefaults = .standard) -> [Self] {
            struct Registry:Decodable { let profiles:[Profile] }
            guard let data = defaults.data(forKey:"accountBook.v1") else { return [] }
            return (try? JSONDecoder().decode(Registry.self,from:data))?.profiles ?? []
        }
    }
    struct Locations { var files = [Root](); var databases = [URL]() }
    static func profileParent(_ home:URL) -> URL { home.resolvingSymlinksInPath().appendingPathComponent("Library/Application Support/Luma/QuotaProfiles") }
    static func locations(_ home:URL, _ environment:[String:String], profiles:[Profile]) -> Locations {
        var result = Locations(), seen = Set<String>()
        func add(_ provider:String, _ folder:URL) {
            func root(_ name:String, source:LocalSession.Source, archived:Bool) {
                let url = folder.appendingPathComponent(name).standardizedFileURL
                if seen.insert(url.path).inserted { result.files.append(.init(url:url,source:source,archived:archived)) }
            }
            switch provider {
            case "codex": root("sessions",source:.codex,archived:false); root("archived_sessions",source:.codex,archived:true)
            case "claude": root("projects",source:.claude,archived:false)
            case "opencode":
                let url = folder.appendingPathComponent("opencode/opencode.db").standardizedFileURL
                if seen.insert(url.path).inserted { result.databases.append(url) }
            default: break
            }
        }
        let home = home.resolvingSymlinksInPath()
        for (provider,key,suffix) in [("codex","CODEX_HOME",".codex"),("claude","CLAUDE_CONFIG_DIR",".claude"),("opencode","XDG_DATA_HOME",".local/share")] {
            add(provider,home.appendingPathComponent(suffix))
            if let custom = environment[key],custom.hasPrefix("/"), custom.rangeOfCharacter(from:.controlCharacters) == nil { add(provider,URL(fileURLWithPath:custom)) }
        }
        for local in LocalOpenCodeProfile.dataHomes(home) { add("opencode", local) }
        for profile in profiles {
            guard (profile.provider == "opencode" && profile.source != "nativeLogin") || (profile.provider == "codex" && profile.source == "codexLive")
                    || (profile.provider == "claude" && profile.source == "claudeStatus") else { continue }
            let folder = profileParent(home).appendingPathComponent(profile.id.uuidString.lowercased())
            var st = stat()
            guard lstat(folder.path,&st) == 0, st.st_mode & S_IFMT == S_IFDIR, st.st_uid == getuid(),
                  st.st_mode & 0o077 == 0, folder.standardizedFileURL.path == folder.resolvingSymlinksInPath().standardizedFileURL.path else { continue }
            add(profile.provider,folder)
        }
        return result
    }
    static func open(_ path:String, root:Root) throws -> (FileHandle,stat) {
        let path = historyPOSIXPath(path)
        guard path.hasPrefix(historyPOSIXPath(root.url.path) + "/"), historyPOSIXPath(URL(fileURLWithPath:path).standardizedFileURL.path) == path,
              path.hasSuffix(".jsonl") else { throw HistoryError.source }
        var fd = Darwin.open("/",O_RDONLY | O_CLOEXEC | O_DIRECTORY)
        let components = URL(fileURLWithPath:path).pathComponents.dropFirst()
        for (i, component) in components.enumerated() {
            let child = openat(fd,component,O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK | (i+1 == components.count ? 0 : O_DIRECTORY))
            close(fd)
            guard child >= 0 else { throw HistoryError.missing }
            fd = child
        }
        let file = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        var stat = stat()
        guard fstat(fd,&stat) == 0, stat.st_mode & S_IFMT == S_IFREG else { throw HistoryError.source }
        return (file,stat)
    }
    static func identity(_ s:stat) -> String { "\(s.st_dev):\(s.st_ino):\(s.st_birthtimespec.tv_sec):\(s.st_birthtimespec.tv_nsec)" }
    static func stamp(_ s:stat) -> String {
        "\(identity(s))/\(s.st_size)/\(s.st_mtimespec.tv_sec):\(s.st_mtimespec.tv_nsec)/\(s.st_ctimespec.tv_sec):\(s.st_ctimespec.tv_nsec)"
    }
    static func hash(_ data:Data) -> String { SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() }
    static func anchor(_ file:FileHandle, offset:Int64) throws -> String {
        guard offset > 0 else { return "" }
        let length = Int(min(offset,2048))
        var data = Data()
        for from in Set([Int64(0),(offset-Int64(length))/2,offset-Int64(length)]).sorted() {
            try file.seek(toOffset:UInt64(from))
            data.append(try file.read(upToCount:length) ?? Data())
        }
        return hash(data)
    }

    // A locator is always the start of a complete JSONL record. An unterminated
    // last record is readable now and will be replaced when the writer appends.
    @discardableResult
    static func lines(_ file:FileHandle, from:Int64, to:Int64,
                      _ consume:(Int64,Data?) throws -> Bool) throws -> Int64 {
        try file.seek(toOffset:UInt64(from))
        var start = from, position = from, line = Data(), oversize = false
        while position < to {
            try Task.checkCancellation()
            guard let chunk = try file.read(upToCount:Int(min(128*1024,to-position))), !chunk.isEmpty else { throw HistoryError.changed }
            var pos = chunk.startIndex
            while pos < chunk.endIndex {
                let nl = chunk[pos...].firstIndex(of:10), end = nl ?? chunk.endIndex
                let count = end-pos
                if !oversize {
                    if count > maxRecord-line.count { oversize = true; line.removeAll() }
                    else { line.append(chunk[pos..<end]) }
                }
                position += Int64(count + (nl == nil ? 0 : 1))
                if nl != nil {
                    if !(try consume(start,oversize ? nil : line)) { return start }
                    start = position; oversize = false; line.removeAll(keepingCapacity:true)
                }
                pos = end + (nl == nil ? 0 : 1)
            }
        }
        if start < to { _ = try consume(start,oversize ? nil : line) }
        return start
    }
    static func collect(_ root:Root, db:HistorySQL, progress:inout HistoryProgress, seen:inout Set<String>) throws {
        let keys:[URLResourceKey] = [.isDirectoryKey,.isSymbolicLinkKey,.isRegularFileKey]
        guard root.url.standardizedFileURL.path == root.url.resolvingSymlinksInPath().standardizedFileURL.path else { progress.unreadable += 1; return }
        guard FileManager.default.fileExists(atPath:root.url.path) else { return }
        var denied = 0
        guard let walk = FileManager.default.enumerator(at:root.url,includingPropertiesForKeys:keys, options:[.skipsHiddenFiles],
                                                        errorHandler:{ _,_ in denied += 1; return true }) else { progress.unreadable += 1; return }
        for case let url as URL in walk {
            try Task.checkCancellation()
            guard let props = try? url.resourceValues(forKeys:Set(keys)) else { denied += 1; continue }
            if props.isSymbolicLink == true { if props.isDirectory == true { walk.skipDescendants() }; continue }
            guard props.isRegularFile == true, url.pathExtension == "jsonl" else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            guard root.source == .claude || name.hasPrefix("rollout-") else { continue }
            do { try update(url,root:root,db:db,progress:&progress); seen.insert(url.path) }
            catch is CancellationError { throw CancellationError() }
            catch let e as HistoryError where e == .cache { throw e }
            catch { denied += 1 }
        }
        progress.unreadable += denied
    }
    private static func update(_ url:URL,root:Root,db:HistorySQL,progress:inout HistoryProgress) throws {
        let (file,status) = try open(url.path,root:root)
        defer { try? file.close() }
        let key = url.path, current = stamp(status)
        let old = try db.rows("SELECT " + SessionHistoryStore.docColumns + " FROM docs d WHERE key=?",[.text(key)]) { SessionHistoryStore.doc($0) }.first
        if old?.stamp == current { return }
        let name = url.deletingPathExtension().lastPathComponent
        var doc = HistoryDoc(key:key,source:root.source.rawValue,session:root.source == .codex ? String(name.suffix(36)) : name,
                             title:name,project:"",archived:root.archived,modified:Double(status.st_mtimespec.tv_sec),stamp:current)
        var from:Int64 = 0
        if let old, old.stamp.hasPrefix(identity(status) + "/"),
           let size = Int64(old.stamp.split(separator:"/").dropFirst().first ?? ""), status.st_size > size,
           old.offset > 0, try anchor(file,offset:old.offset) == old.anchor {
            from = old.offset; doc.project = old.project; doc.title = old.title; doc.skipped = old.skipped
        }
        try db.transaction {
            if from == 0 { try db.write("DELETE FROM docs WHERE key=?",[.text(key)]) }
            else {
                try db.write("DELETE FROM lines WHERE doc=? AND CAST(locator AS INTEGER)>=? AND locator<>''",[.text(key),.number(from)])
            }
            try SessionHistoryStore.save(doc,db:db)
            try db.prepare(SessionHistoryStore.insert) { stmt in
                doc.offset = try lines(file,from:from,to:status.st_size) { start,line in
                    guard let line else { doc.skipped += 1; return true }
                    if line.isEmpty { return true }
                    guard let obj = (try? JSONSerialization.jsonObject(with:line)) as? [String:Any] else {
                        // A writer can finish this unterminated record in its next append.
                        if start + Int64(line.count) < status.st_size { doc.skipped += 1 }
                        return true
                    }
                    let payload = obj["payload"] as? [String:Any]
                    if doc.project.isEmpty, let path = usageDirectory((obj["cwd"] as? String) ?? (payload?["cwd"] as? String)) { doc.project = path }
                    if let title = (obj["customTitle"] ?? obj["aiTitle"] ?? obj["summary"] ?? payload?["thread_name"]) as? String, !title.isEmpty {
                        doc.title = String(title.prefix(300))
                    }
                    for field in SessionSearchScope.allCases {
                        if let text = SessionLibrary.record(obj,source:root.source,scope:field) {
                            try SessionHistoryStore.index(text,doc:key,locator:String(start),field:field.rawValue,using:stmt,db:db)
                        }
                    }
                    return true
                }
            }
            var after = stat()
            guard fstat(file.fileDescriptor,&after) == 0,
                  stamp(after) == current || (identity(after) == identity(status) && after.st_size > status.st_size) else { throw HistoryError.changed }
            doc.anchor = try anchor(file,offset:doc.offset)
            try SessionHistoryStore.save(doc,db:db)
            try SessionHistoryStore.indexMetadata(doc,db:db)
        }
        progress.readBytes += status.st_size-from
    }
    static func original(_ hit:HistoryMatch, roots:[Root]) throws -> String {
        guard let root = roots.first(where:{ $0.source.rawValue == hit.doc.source && historyPOSIXPath(hit.doc.key).hasPrefix(historyPOSIXPath($0.url.path) + "/") }) else { throw HistoryError.source }
        let (file, status) = try open(hit.doc.key,root:root)
        defer { try? file.close() }
        guard hit.doc.stamp.hasPrefix(identity(status) + "/") else { throw HistoryError.changed }
        if hit.field == SessionHistoryStore.metadata {
            guard stamp(status) == hit.doc.stamp else { throw HistoryError.changed }
            return [hit.doc.title,hit.doc.project,hit.doc.session].filter { !$0.isEmpty }.joined(separator:"\n")
        }
        guard let field = SessionSearchScope(rawValue:hit.field), let offset = Int64(hit.locator), offset >= 0, offset < status.st_size else { throw HistoryError.changed }
        var text:String?
        try lines(file,from:offset,to:status.st_size) { _,line in
            if let line, let obj = (try? JSONSerialization.jsonObject(with:line)) as? [String:Any] { text = SessionLibrary.record(obj,source:root.source,scope:field) }
            return false
        }
        guard let text else { throw HistoryError.changed }
        return text
    }
}
