import Combine
import CoreServices
import Darwin
import Foundation

private final class DownloadEventReceiver {
    let receive: @MainActor ([String], Bool, Bool) -> Void
    init(_ action: @escaping @MainActor ([String],Bool,Bool) -> Void) { receive = action }
}

private final class DownloadEventStream {
    private var stream: FSEventStreamRef?
    private let receiver: DownloadEventReceiver

    init?(root: URL, since: FSEventStreamEventId,
          receive: @escaping @MainActor ([String],Bool,Bool) -> Void) {
        receiver = DownloadEventReceiver(receive)
        var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(receiver).toOpaque(),retain:nil,release:nil,copyDescription:nil)
        let options = kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot | kFSEventStreamCreateFlagNoDefer
        stream = FSEventStreamCreate(nil,{ _,ctx,count,rawPaths,flags,_ in
            guard let ctx else { return }
            let handler = Unmanaged<DownloadEventReceiver>.fromOpaque(ctx).takeUnretainedValue()
            let paths = rawPaths.assumingMemoryBound(to: UnsafePointer<CChar>?.self)
            var observed = [String]()
            var dropped = false
            var changedRoot = false
            let lost = UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagKernelDropped | kFSEventStreamEventFlagUserDropped)
            for i in 0..<count {
                dropped = dropped || (flags[i] & lost != 0)
                changedRoot = changedRoot || (flags[i] & UInt32(kFSEventStreamEventFlagRootChanged) != 0)
                if let path = paths[i] { observed.append(String(cString:path)) }
            }
            MainActor.assumeIsolated { handler.receive(observed,dropped,changedRoot) }
        }, &context, [root.path] as CFArray, since, 0.15, UInt32(options))
        guard let stream else { return nil }
        FSEventStreamSetDispatchQueue(stream,.main)
        guard FSEventStreamStart(stream) else { FSEventStreamInvalidate(stream); FSEventStreamRelease(stream); self.stream = nil; return nil }
    }

    func stop() {
        guard let stream else { return }
        FSEventStreamStop(stream); FSEventStreamInvalidate(stream); FSEventStreamRelease(stream)
        self.stream = nil
    }
    deinit { stop() }
}

struct DownloadFinding: Identifiable {
    let id = UUID()
    let url: URL
    let stamp: CareStamp
    let date: Date
    let signature: String
}

@MainActor
final class DownloadProtection: ObservableObject {
    static let shared = DownloadProtection(
        directory:FileManager.default.urls(for:.downloadsDirectory,in:.userDomainMask).first,
        defaults:.standard)
    private let pref = "protection.watchDownloads"
    private let directory: URL?
    private let dependencies: () -> ClamInstallation
    private let defaults: UserDefaults?
    private let delay: TimeInterval
    private var stream: DownloadEventStream?
    private var monitor: MalwareScanner?
    private var root: URL?
    private var rootStamp: CareStamp?
    private var previous: [URL:CareStamp] = [:]
    private var pending: [URL:(stamp:CareStamp,due:TimeInterval)] = [:]
    private var timer: Task<Void,Never>?
    private var startup: Task<Void,Never>?
    private var generation = UUID()
    @Published private(set) var enabled = false
    @Published private(set) var enabling = false
    @Published private(set) var active: URL?
    @Published private(set) var findings: [DownloadFinding] = []
    @Published private(set) var completed = 0
    @Published private(set) var message: String?

    init(directory: URL?, defaults:UserDefaults? = nil, delay:TimeInterval = 1.8,
         dependencies:@escaping () -> ClamInstallation = { .detect() }) {
        self.directory = directory
        self.defaults = defaults
        self.delay = delay
        self.dependencies = dependencies
    }

    func restore() { if defaults?.bool(forKey:pref) == true { enable() } }

    func enable() {
        guard !enabling && !enabled else { return }
        let setup = dependencies()
        guard setup.ready else { message = "需要本地 ClamAV 引擎和可读签名库。"; return }
        guard let directory, let anchor = CareFiles.canonical(directory),
              directory.path == anchor.path, let stamp = CareStamp.read(anchor),stamp.isDirectory else {
            message = "下载目录不可用或为符号链接。"; return
        }
        let id = UUID()
        generation = id
        root = anchor; rootStamp = stamp; message = nil; enabling = true
        // Snapshot existing regular files so enabling protection never scans a backlog.
        let since = FSEventsGetCurrentEventId()
        startup = Task { [self] in
            do {
                let baseline = Task.detached(priority:.utility) { try Self.snapshot(anchor) }
                let snapshot = try await withTaskCancellationHandler(operation:{try await baseline.value},onCancel:{baseline.cancel()})
                guard generation == id, !Task.isCancelled else { return }
                previous = snapshot
                guard let source = DownloadEventStream(root:anchor,since:since,receive:{ [weak self] paths,dropped,changedRoot in
                    self?.events(paths,dropped:dropped,changedRoot:changedRoot)
                }) else { throw CareFailure("系统文件事件流不可用。") }
                stream = source
                monitor = MalwareScanner(installation:setup)
                enabling = false; enabled = true; defaults?.set(true,forKey:pref)
            } catch {
                guard generation == id else { return }
                disable(); message = "无法监听下载目录。 " + error.localizedDescription
            }
        }
    }

    nonisolated private static func eligibleName(_ url:URL) -> Bool {
        let name = url.lastPathComponent.lowercased()
        guard !name.hasPrefix("."), !name.hasSuffix("~") else { return false }
        return !["crdownload","download","partial","part","tmp","temp","opdownload","filepart","aria2","icloud"].contains(url.pathExtension.lowercased())
    }

    nonisolated private static func snapshot(_ root:URL) throws -> [URL:CareStamp] {
        var result = [URL:CareStamp]()
        for url in try FileManager.default.contentsOfDirectory(at:root,includingPropertiesForKeys:[],options:.skipsHiddenFiles) where eligibleName(url) {
            try Task.checkCancellation()
            if let stamp = CareStamp.read(url), stamp.isRegular && stamp.isOnline { result[url] = stamp }
        }
        return result
    }

    private func events(_ paths:[String],dropped:Bool,changedRoot:Bool) {
        guard enabled, let root, let rootStamp else { return }
        guard !changedRoot && CareStamp.read(root)?.sameObject(as:rootStamp) == true else {
            disable(); message = "下载目录已更换，保护已停止。"; return
        }
        if dropped {
            do {
                let entries = try Self.snapshot(root)
                for url in Set(previous.keys).union(entries.keys) { observe(url) }
            } catch { message = "目录事件不完整。 " + error.localizedDescription }
        } else {
            for path in Set(paths) {
                let url = URL(fileURLWithPath:path)
                if url.deletingLastPathComponent().path == root.path { observe(url) }
            }
        }
        schedule()
    }

    private var tracked = Set<URL>()
    private func observe(_ url:URL) {
        guard Self.eligibleName(url) else { return }
        guard let stamp = CareStamp.read(url), stamp.isRegular && stamp.isOnline else {
            previous.removeValue(forKey:url); pending.removeValue(forKey:url); tracked.remove(url); return
        }
        if let old = previous[url], old.sameObject(as:stamp), !tracked.contains(url) { return }
        if previous[url] == stamp { return }
        previous[url] = stamp; tracked.insert(url)
        pending[url] = (stamp,ProcessInfo.processInfo.systemUptime + delay)
    }

    private func schedule() {
        timer?.cancel(); timer = nil
        guard enabled, active == nil, let due = pending.values.map(\.due).min() else { return }
        let nanos = UInt64(max(0, due - ProcessInfo.processInfo.systemUptime) * 1_000_000_000)
        timer = Task {
            try? await Task.sleep(nanoseconds:nanos)
            if !Task.isCancelled { drain() }
        }
    }

    private func drain() {
        guard enabled, active == nil, let monitor, let root, let rootStamp,
              let (url, candidate) = pending.min(by:{ $0.value.due < $1.value.due }) else { return }
        pending.removeValue(forKey:url)
        guard CareStamp.read(root)?.sameObject(as:rootStamp) == true,
              url.deletingLastPathComponent().path == root.path,
              let current = CareStamp.read(url), current == candidate.stamp,
              current.isRegular, current.isOnline, current.device == rootStamp.device else {
            observe(url); schedule(); return
        }
        // Give ClamAV a verified descriptor as stdin. A subsequent rename cannot
        // redirect this check into a symlink target or cause a recursive scan.
        let fd = open(url.path,O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { message = "无法读取下载文件：" + url.lastPathComponent; schedule(); return }
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var value = stat()
        guard fstat(fd,&value) == 0 && CareStamp(value) == current else { observe(url); schedule(); return }
        active = url
        let id = generation
        monitor.start(target:url,input:handle) { [weak self] report in
            guard let self, generation == id, enabled else { return }
            active = nil
            guard CareStamp.read(url) == current else { observe(url); schedule(); return }
            switch report.outcome {
            case .findings:
                findings.insert(DownloadFinding(url:url,stamp:current,date:Date(),signature:report.details),at:0)
                findings = Array(findings.prefix(50))
                completed += 1
                message = "ClamAV 在下载文件中报告命中：" + url.lastPathComponent
            case .incomplete: message = "未完整检查 " + url.lastPathComponent
            case .clean: completed += 1
            case .cancelled: break
            }
            schedule()
        }
    }

    func cancelCurrent() { monitor?.cancel() }

    func disable(persist:Bool = true) {
        generation = UUID()
        startup?.cancel(); startup = nil; stream?.stop(); stream = nil
        timer?.cancel(); timer = nil; monitor?.cancel(); monitor = nil
        pending.removeAll(); previous.removeAll(); tracked.removeAll(); active = nil
        root = nil; rootStamp = nil; enabled = false; enabling = false
        if persist { defaults?.set(false,forKey:pref) }
    }
}
