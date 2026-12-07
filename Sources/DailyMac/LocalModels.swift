import CoreFoundation
import Darwin
import Foundation

enum LocalModelStore: String, CaseIterable, Sendable {
    case ollama = "Ollama", huggingFace = "Hugging Face", lmStudio = "LM Studio"
}

struct ModelFileID: Hashable { let device: dev_t; let inode: ino_t }
struct LocalModel: Identifiable, Sendable {
    let store: LocalModelStore
    let title: String
    let location: URL
    let referencedBytes: Int64
    let sharedBytes: Int64
    let reason: String
    let candidate: CareFile?
    var id: URL { location }
}

struct LocalModelIndex: Sendable {
    let rows: [LocalModel]
    let uniqueBytes: Int64
    let sharedBytes: Int64
    let unmatchedBlobBytes: Int64
    let partial: Set<LocalModelStore>
}

struct ModelDraft {
    let store: LocalModelStore
    let name: String
    let url: URL
    var files: [ModelFileID: Int64] = [:]
    var reason: String
    var candidate: CareFile?
    mutating func add(_ stamp: CareStamp) {
        if stamp.isOnline, stamp.isRegular { files[ModelFileID(device: stamp.device, inode: stamp.inode)] = stamp.size }
    }
}

final class LocalModelsScanner {
    let home: URL
    let environment: [String: String]
    let locality: CareLocality
    let fm = FileManager.default
    var drafts: [ModelDraft] = []
    var partial: Set<LocalModelStore> = []
    var targets = Set<String>()
    var visited: [LocalModelStore: Int] = [:]
    var blobs: [ModelFileID: Int64] = [:]
    var manifestBudget = 8 * 1024 * 1024

    init(home: URL, environment: [String: String], locality: CareLocality) {
        self.home = CareFiles.canonical(home) ?? home.standardizedFileURL
        self.environment = environment
        self.locality = locality
    }

    func configured(_ variable: String, default fallback: URL) -> URL {
        if let value = environment[variable], value.hasPrefix("/") { return URL(fileURLWithPath: value).standardizedFileURL }
        return fallback
    }

    func entries(_ directory: URL, store: LocalModelStore) throws -> [URL] {
        try Task.checkCancellation()
        guard visited[store, default: 0] < 16_000 else { partial.insert(store); return [] }
        guard let stat = CareStamp.read(directory) else {
            if errno != ENOENT && errno != ENOTDIR { partial.insert(store) }
            return []
        }
        if stat.mode & S_IFMT == S_IFLNK { rememberLink(directory); partial.insert(store); return [] }
        guard stat.isDirectory else { return [] }
        guard stat.isOnline else { partial.insert(store); return [] }
        guard CareFiles.canonical(directory)?.path == directory.path else { partial.insert(store); return [] }
        guard let reader = fm.enumerator(at: directory, includingPropertiesForKeys: [],
                                         options: [.skipsSubdirectoryDescendants], errorHandler: { _, _ in
            self.partial.insert(store); return false
        }) else { partial.insert(store); return [] }
        var children: [URL] = []
        for case let file as URL in reader {
            if visited[store, default: 0] >= 16_000 { partial.insert(store); break }
            visited[store, default: 0] += 1
            if visited[store, default: 0] % 64 == 0 { try Task.checkCancellation() }
            children.append(file)
        }
        return children
    }

    func walk(_ root: URL, store: LocalModelStore, process: (URL, CareStamp) throws -> Void) throws {
        var stack: [(URL, Int)] = [(root, 0)]
        while let (directory, depth) = stack.popLast() {
            for file in try entries(directory, store: store) {
                guard let stamp = CareStamp.read(file) else { partial.insert(store); continue }
                if stamp.isDirectory {
                    if depth < 10 && stamp.isOnline { stack.append((file, depth + 1)) }
                    else { partial.insert(store) }
                } else { try process(file, stamp) }
            }
        }
    }

    func rememberLink(_ file: URL) {
        guard let target = try? fm.destinationOfSymbolicLink(atPath: file.path) else { return }
        let link = target.hasPrefix("/") ? URL(fileURLWithPath: target) : file.deletingLastPathComponent().appendingPathComponent(target)
        targets.insert(CareFiles.canonical(link)?.path ?? link.standardizedFileURL.path)
    }

    func read(_ file: URL, stamp: CareStamp, maxBytes: Int) -> Data? {
        guard stamp.isRegular, stamp.isOnline, CareFiles.canonical(file)?.path == file.path,
              (try? locality.requireLocal(file)) != nil else { return nil }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var st = stat()
        guard fstat(fd, &st) == 0, CareStamp(st) == stamp else { return nil }
        return try? handle.read(upToCount: maxBytes)
    }

    func finish() -> LocalModelIndex {
        var refs: [ModelFileID: Int] = [:]
        var files: [ModelFileID: Int64] = [:]
        for draft in drafts {
            for (id, bytes) in draft.files { refs[id, default: 0] += 1; files[id] = bytes }
        }
        func isTarget(_ file: URL) -> Bool {
            var location = file
            while location.path != "/" && !location.path.isEmpty {
                if targets.contains(location.path) { return true }
                location.deleteLastPathComponent()
            }
            return false
        }
        var rows: [LocalModel] = []
        for draft in drafts {
            let shared = draft.files.reduce(Int64(0)) { $0 + (refs[$1.key, default: 0] > 1 ? $1.value : 0) }
            var candidate = draft.candidate
            var reason = draft.reason
            if let file = candidate, shared > 0 || !partial.isEmpty || isTarget(file.url) {
                candidate = nil
                reason = "发现其他引用或未能完整核对模型目录。"
            }
            rows.append(LocalModel(store: draft.store, title: draft.name, location: draft.url,
                                   referencedBytes: draft.files.values.reduce(0, +), sharedBytes: shared,
                                   reason: reason, candidate: candidate))
        }
        rows.sort { $0.referencedBytes == $1.referencedBytes ? $0.id.path < $1.id.path : $0.referencedBytes > $1.referencedBytes }
        let unmatched = blobs.filter { files[$0.key] == nil }.values.reduce(0, +)
        return LocalModelIndex(rows: rows, uniqueBytes: files.values.reduce(0, +) + unmatched,
                               sharedBytes: files.reduce(Int64(0)) { $0 + (refs[$1.key, default: 0] > 1 ? $1.value : 0) },
                               unmatchedBlobBytes: unmatched, partial: partial)
    }
}

enum LocalModels {
    static func scan(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                     environment: [String: String] = ProcessInfo.processInfo.environment, locality: CareLocality? = nil) throws -> LocalModelIndex {
        let scanner = LocalModelsScanner(home: home, environment: environment, locality: locality ?? CareLocality(home: home))
        try scanner.ollama()
        try scanner.huggingFace()
        try scanner.lmStudio()
        return scanner.finish()
    }

    static func trash(_ selection: LocalModel, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                      environment: [String: String] = ProcessInfo.processInfo.environment, locality: CareLocality? = nil,
                      isIdle: (URL) -> Bool = LocalModels.modelIsIdle,
                      sink: (NSURL) throws -> Void = AgentArtifactScanner.trashReference) throws {
        let local = locality ?? CareLocality(home: home)
        guard let chosen = selection.candidate else { throw CareFailure("该模型包含共享权重或配套文件。") }
        let fresh = try scan(home: home, environment: environment, locality: local)
        guard let current = fresh.rows.first(where: { $0.id == selection.id })?.candidate,
              current.url == chosen.url, current.stamp == chosen.stamp,
              CareFiles.canonical(current.url)?.path == current.url.path else { throw CareFailure("文件或模型引用已变化，请重新扫描。") }
        guard let reference = CFURLCreateFileReferenceURL(nil, current.url as CFURL, nil)?.takeRetainedValue(),
              (CFURLGetString(reference) as String).hasPrefix("file:///.file/id=") else {
            throw CareFailure("未能取得模型文件的稳定标识。")
        }
        var failure: NSError?
        var outcome: Result<Void, Error> = .failure(CareFailure("未能协调模型文件。"))
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: current.url, options: .forMoving, error: &failure) { _ in
            outcome = Result {
                try Task.checkCancellation()
                try local.requireLocal(current.url)
                var st = stat()
                guard let resolved = CFURLCreateFilePathURL(nil, reference, nil)?.takeRetainedValue(),
                      (resolved as URL).standardizedFileURL.path == current.url.standardizedFileURL.path,
                      CareFiles.canonical(current.url)?.path == current.url.path,
                      lstat(current.url.path, &st) == 0, st.st_nlink == 1, st.st_uid == geteuid(), CareStamp(st) == current.stamp else {
                    throw CareFailure("模型文件已变化，请重新扫描。")
                }
                guard isIdle(current.url) else { throw CareFailure("模型文件正在使用，或无法确认运行状态。请退出模型运行时后重试。") }
                try sink(reference as NSURL)
            }
        }
        if let failure { throw failure }
        try outcome.get()
    }

    static func modelIsIdle(_ url: URL) -> Bool {
        // This includes mapped vnodes after the original descriptor closes. Also look
        // for known model runtimes that can finish uploading weights to GPU memory.
        var holder: pid_t = 0
        let openBytes = proc_listpidspath(UInt32(PROC_ALL_PIDS), 0, url.path, UInt32(PROC_LISTPIDSPATH_EXCLUDE_EVTONLY), &holder, Int32(MemoryLayout<pid_t>.size))
        guard openBytes == 0 else { return false }
        let type = UInt32(PROC_UID_ONLY)
        let uid = UInt32(geteuid())
        let size = proc_listpids(type, uid, nil, 0)
        guard size > 0 && size <= 4_000_000 else { return false }
        var pids = [pid_t](repeating: 0, count: Int(size) / MemoryLayout<pid_t>.size + 128)
        let capacity = pids.count * MemoryLayout<pid_t>.size
        let used = proc_listpids(type, uid, &pids, Int32(capacity))
        guard used > 0 && used < capacity else { return false }
        var bytes = [CChar](repeating: 0, count: 4096)
        for pid in pids.prefix(Int(used) / MemoryLayout<pid_t>.size) where pid > 0 {
            if proc_pidpath(pid, &bytes, UInt32(bytes.count)) > 0 {
                let path = String(cString: bytes).lowercased()
                if path.contains("/lm studio.app/") || path.contains("/.lmstudio/extensions/backends/")
                    || path.contains("/.lmstudio/bin/") || path.hasSuffix("/llmster") { return false }
            } else {
                // Some signed updaters deny path inspection but expose their executable
                // name. Keep common host runtimes when their bundle cannot be identified.
                if kill(pid, 0) != 0 && errno == ESRCH { continue }
                guard proc_name(pid, &bytes, UInt32(bytes.count)) > 0 else { return false }
                let name = String(cString: bytes).lowercased()
                if ["lm studio", "lmstudio", "llmster", "llama", "mlx", "python", "node", "electron", "lms"].contains(where: { name.hasPrefix($0) }) { return false }
            }
        }
        return true
    }
}
