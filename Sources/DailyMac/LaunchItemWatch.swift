import Combine
import CryptoKit
import Darwin
import Foundation
import UserNotifications

enum LaunchItemScope: String, Codable, CaseIterable {
    case userAgents, machineAgents, machineDaemons

    var title: String {
        switch self {
        case .userAgents: return "用户启动项"
        case .machineAgents: return "共享启动项"
        case .machineDaemons: return "系统守护进程"
        }
    }

    var leaf: String { self == .machineDaemons ? "LaunchDaemons" : "LaunchAgents" }
}

struct LaunchItemReader {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var machineLibrary = URL(fileURLWithPath: "/Library", isDirectory: true)

    struct Revision: Equatable {
        let device: dev_t
        let inode: ino_t
        let ctime: Int
        let ctimeNanos: Int
        let size: off_t

        init(_ info: stat) {
            device = info.st_dev
            inode = info.st_ino
            ctime = info.st_ctimespec.tv_sec
            ctimeNanos = info.st_ctimespec.tv_nsec
            size = info.st_size
        }
    }

    struct Snapshot {
        var hashes: [String: Data] = [:]
        var revisions: [String: Revision] = [:]
        var bytesRead = 0
        var unknown = Set<String>()
        var issue: String?
    }

    func folder(_ scope: LaunchItemScope) -> URL {
        (scope == .userAgents ? home.appending(path: "Library") : machineLibrary).appending(path: scope.leaf)
    }

    private func directory(_ scope: LaunchItemScope) throws -> Int32? {
        let base = scope == .userAgents ? home : machineLibrary
        var fd = open(base.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw ScanIssue("上级目录不可读") }
        for part in (scope == .userAgents ? ["Library", scope.leaf] : [scope.leaf]) {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
            let why = errno
            close(fd)
            if next < 0 && why == ENOENT { return nil }
            guard next >= 0 else { throw ScanIssue("目录不可读或为符号链接") }
            fd = next
        }
        return fd
    }

    private struct ScanIssue: Error {
        let text: String
        init(_ text: String) { self.text = text }
    }

    func scan(_ scope: LaunchItemScope, previous: Snapshot? = nil) -> Snapshot {
        do {
            guard let fd = try directory(scope) else { return Snapshot() }
            guard let stream = fdopendir(fd) else { close(fd); throw ScanIssue("无法列出目录") }
            defer { closedir(stream) }
            var before = stat()
            guard fstat(fd, &before) == 0 else { throw ScanIssue("目录信息不可读") }
            var result = Snapshot()
            var entries = 0
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    if errno != 0 { throw ScanIssue("目录读取未完成") }
                    break
                }
                entries += 1
                guard entries <= 4096 else { throw ScanIssue("超过目录条目上限") }
                guard !Task.isCancelled else { throw ScanIssue("本次检查已取消") }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { bytes in
                    String(bytes: bytes.prefix { $0 != 0 }, encoding: .utf8)
                }
                guard let name, name.lowercased().hasSuffix(".plist") else { continue }
                guard result.hashes.count + result.unknown.count < 512 else { throw ScanIssue("超过启动项数量上限") }
                if let (digest, revision) = try fingerprint(parent: fd, name: name, previous: previous, bytesRead: &result.bytesRead) {
                    result.hashes[name] = digest
                    result.revisions[name] = revision
                } else {
                    result.unknown.insert(name)
                }
            }
            // A replaced or concurrently edited directory must not generate a list of removals.
            guard let current = try directory(scope) else { throw ScanIssue("检查期间目录发生变化") }
            defer { close(current) }
            var after = stat()
            guard fstat(current, &after) == 0, Self.unchanged(before, after) else {
                throw ScanIssue("检查期间目录发生变化")
            }
            return result
        } catch {
            return Snapshot(issue: (error as? ScanIssue)?.text ?? "检查未完成")
        }
    }

    private func fingerprint(parent: Int32, name: String, previous: Snapshot?, bytesRead: inout Int) throws -> (Data, Revision)? {
        var entry = stat()
        guard fstatat(parent, name, &entry, AT_SYMLINK_NOFOLLOW) == 0, entry.st_mode & S_IFMT == S_IFREG,
              entry.st_nlink == 1, entry.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        let revision = Revision(entry)
        if previous?.revisions[name] == revision, let known = previous?.hashes[name] { return (known, revision) }
        let fd = openat(parent, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var start = stat(), end = stat()
        guard fstat(fd, &start) == 0, start.st_mode & S_IFMT == S_IFREG, start.st_nlink == 1,
              start.st_flags & UInt32(SF_DATALESS) == 0, (0...262_144).contains(start.st_size) else { return nil }
        guard bytesRead + Int(start.st_size) <= 8 * 1024 * 1024 else { throw ScanIssue("超过单目录读取上限") }
        bytesRead += Int(start.st_size)
        // FileHandle returns nil at EOF for an empty regular file.
        do {
            let data = try handle.read(upToCount: Int(start.st_size) + 1) ?? Data()
            guard data.count == start.st_size,
                  fstatat(parent, name, &end, AT_SYMLINK_NOFOLLOW) == 0, Self.unchanged(start, end) else { return nil }
            return (Data(SHA256.hash(data: data)), Revision(end))
        } catch { return nil }
    }

    private static func unchanged(_ a: stat, _ b: stat) -> Bool {
        Revision(a) == Revision(b)
    }
}

struct LaunchItemEvent: Codable, Identifiable {
    enum Kind: String, Codable { case added = "新增", modified = "内容变更", removed = "移除", unverified = "内容待核对" }
    let id: UUID
    let scope: LaunchItemScope
    let file: String
    let kind: Kind
    let date: Date
}

struct LaunchItemLedger: Codable {
    // Keys with an unknown fingerprint are kept so an unreadable item won't become a false deletion.
    struct Baseline: Codable {
        var hashes: [String: Data]
        var unknown: Set<String>
    }
    var baselines = [String: Baseline]()
    var history = [LaunchItemEvent]()
    var checked: Date?

    @discardableResult mutating func apply(_ snapshots: [LaunchItemScope: LaunchItemReader.Snapshot], at date: Date) -> Int {
        var events = [LaunchItemEvent]()
        for scope in LaunchItemScope.allCases {
            guard let next = snapshots[scope], next.issue == nil else { continue }
            var hashes = next.hashes
            if let prior = baselines[scope.rawValue] {
                let known = Set(prior.hashes.keys).union(prior.unknown)
                for name in known.union(next.hashes.keys).union(next.unknown).sorted() {
                    let kind: LaunchItemEvent.Kind
                    if next.unknown.contains(name) {
                        // Preserve the last readable digest across permission or file-type changes.
                        if let old = prior.hashes[name] { hashes[name] = old }
                        if prior.unknown.contains(name) { continue }
                        kind = .unverified
                    } else if !known.contains(name) { kind = .added }
                    else if next.hashes[name] == nil { kind = .removed }
                    else if let old = prior.hashes[name], next.hashes[name] != old { kind = .modified }
                    else { continue }
                    events.append(.init(id: UUID(), scope: scope, file: name, kind: kind, date: date))
                }
            }
            baselines[scope.rawValue] = .init(hashes: hashes, unknown: next.unknown)
        }
        history = Array((events + history).prefix(50))
        checked = date
        return events.count
    }
}

@MainActor final class LaunchItemWatch: ObservableObject {
    static let shared = LaunchItemWatch()
    private let reader: LaunchItemReader
    private let defaults: UserDefaults
    private let settingsKey = "luma.launchItemWatch.enabled"
    private let alertsKey = "luma.launchItemWatch.alerts"
    private let ledgerKey = "luma.launchItemWatch.ledger.v1"
    private var loop: Task<Void, Never>?
    private var generation = UUID()
    private var snapshotsByScope: [LaunchItemScope: LaunchItemReader.Snapshot] = [:]
    @Published private(set) var enabled: Bool
    @Published private(set) var alerts: Bool
    @Published private(set) var busy = false
    @Published private(set) var ledger = LaunchItemLedger()
    @Published private(set) var coverage: [String] = []
    @Published private(set) var notificationNote: String?

    init(reader: LaunchItemReader = .init(), defaults: UserDefaults = .standard) {
        self.reader = reader
        self.defaults = defaults
        enabled = defaults.bool(forKey: settingsKey)
        alerts = defaults.bool(forKey: alertsKey)
        if enabled, let data = defaults.data(forKey: ledgerKey),
           let saved = try? JSONDecoder().decode(LaunchItemLedger.self, from: data) { ledger = saved }
    }

    func restore() {
        guard enabled, loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
            }
        }
    }

    func setEnabled(_ on: Bool) {
        guard enabled != on else { return }
        generation = UUID()
        enabled = on
        defaults.set(on, forKey: settingsKey)
        if on { restore() }
        else {
            loop?.cancel()
            loop = nil
            busy = false
            ledger = LaunchItemLedger()
            coverage = []
            snapshotsByScope = [:]
            alerts = false
            notificationNote = nil
            defaults.removeObject(forKey: ledgerKey)
            defaults.removeObject(forKey: alertsKey)
        }
    }

    func setAlerts(_ on: Bool) async {
        let token = generation
        do {
            let allowed: Bool
            if on, enabled, Bundle.main.bundleURL.pathExtension == "app" {
                allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert])
            } else { allowed = false }
            guard token == generation else { return }
            alerts = allowed
            notificationNote = on && !allowed ? "请在系统设置的通知中允许栖光发送提醒。" : nil
        } catch {
            guard token == generation else { return }
            alerts = false
            notificationNote = error.localizedDescription
        }
        defaults.set(alerts, forKey: alertsKey)
    }

    func refresh() async {
        guard enabled, !busy else { return }
        let token = generation
        busy = true
        let previous = snapshotsByScope
        let worker = Task.detached(priority: .utility) { [reader] in
            LaunchItemScope.allCases.map { ($0, reader.scan($0, previous: previous[$0])) }
        }
        let snapshots = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
        guard enabled, token == generation else { return }
        busy = false
        guard !Task.isCancelled else { return }
        for (scope, scan) in snapshots where scan.issue == nil { snapshotsByScope[scope] = scan }
        coverage = snapshots.compactMap { scope, scan in
            if let issue = scan.issue { return scope.title + "：" + issue }
            if !scan.unknown.isEmpty { return scope.title + "：有 " + String(scan.unknown.count) + " 个文件无法核对内容" }
            return nil
        }
        var updated = ledger
        let added = updated.apply(Dictionary(uniqueKeysWithValues: snapshots), at: Date())
        ledger = updated
        if let data = try? JSONEncoder().encode(updated) { defaults.set(data, forKey: ledgerKey) }
        guard added > 0, alerts, Bundle.main.bundleURL.pathExtension == "app" else { return }
        let content = UNMutableNotificationContent()
        content.title = "启动项发生变化"
        content.body = "此次发现 " + String(added) + " 项变化，可在栖光的恶意软件检查中查看。"
        do {
            try await UNUserNotificationCenter.current().add(.init(identifier: "luma.launchItemChanges", content: content, trigger: nil))
        } catch { if token == generation { notificationNote = error.localizedDescription } }
    }

    func location(of event: LaunchItemEvent) -> URL { reader.folder(event.scope).appendingPathComponent(event.file) }
}
