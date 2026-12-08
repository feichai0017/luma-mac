import Darwin
import Foundation

struct GrowthTrack: Codable {
    let scope: GrowthScope
    var samples = [GrowthSample]()
    var attempt: GrowthSample?

    mutating func record(_ sample: GrowthSample, calendar: Calendar) {
        guard attempt.map({ $0.time <= sample.time }) ?? true else { return }
        attempt = sample
        guard sample.complete else { return }
        if let old = samples.last, old.rootIdentity != sample.rootIdentity { samples.removeAll() }
        // Keep both ends of the day so an explicit rescan can show today's growth.
        if samples.last?.time == sample.time { samples.removeLast() }
        if samples.count >= 2, calendar.isDate(samples[samples.count - 2].time, inSameDayAs: sample.time) {
            samples.removeLast()
        }
        samples.append(sample)
        let cutoff = calendar.date(byAdding: .day, value: -31, to: sample.time) ?? sample.time
        samples.removeAll { $0.time < cutoff }
    }

    func baseline(days: Int, asOf: Date, calendar: Calendar = .current) -> GrowthSample? {
        guard attempt?.complete == true, let latest = samples.last,
              let floor = calendar.date(byAdding: .day, value: -days, to: asOf) else { return nil }
        return samples.first { $0.time >= floor && $0.time < latest.time }
    }
}

struct GrowthHistory: Codable {
    var projects = [String]()
    var agentsEnabled = false
    var lastCheck: Date?
    var tracks = [String: GrowthTrack]()

    var scopes: [GrowthScope] {
        let projects = projects.map { GrowthScope(kind: .project, key: $0) }
        return projects + (agentsEnabled ? AgentProductRule.all.map { GrowthScope(kind: .agent, key: $0.id) } : [])
    }

    mutating func addProject(_ url: URL) throws {
        let project = url.standardizedFileURL.resolvingSymlinksInPath()
        let path = project.path
        guard (try project.resourceValues(forKeys: [.isDirectoryKey])).isDirectory == true,
              path != "/", !projects.contains(where: { old in
                path == old || path.hasPrefix(old + "/") || old.hasPrefix(path + "/")
              }) else { throw GrowthError.overlap }
        guard projects.count < 16 else { throw GrowthError.capacity }
        projects.append(path)
        lastCheck = nil
    }
    mutating func remove(_ scope: GrowthScope) {
        projects.removeAll { $0 == scope.key }
        tracks.removeValue(forKey: scope.id)
    }
    mutating func setAgents(_ enabled: Bool) {
        agentsEnabled = enabled
        if enabled { lastCheck = nil }
        if !enabled { tracks = tracks.filter { $0.value.scope.kind != .agent } }
    }

    mutating func apply(_ captures: [(GrowthScope, GrowthSample)], at time: Date, calendar: Calendar = .current) {
        let allowed = Set(scopes.map(\.id))
        for (scope, sample) in captures where allowed.contains(scope.id) {
            if scope.kind == .agent && !sample.foundRoot && sample.complete && tracks[scope.id] == nil { continue }
            var track = tracks[scope.id] ?? GrowthTrack(scope: scope)
            track.record(sample, calendar: calendar)
            tracks[scope.id] = track
        }
        lastCheck = max(lastCheck ?? time, time)
    }

    struct Ranked: Identifiable {
        let track: GrowthTrack
        let previous: GrowthSample?
        var id: String { track.scope.id }
        var current: GrowthSample? { track.attempt }
        var delta: Int64? {
            guard let current, let previous else { return nil }
            return current.bytes - previous.bytes
        }
    }
    func ranked(days: Int, asOf: Date = Date()) -> [Ranked] {
        tracks.values.map { Ranked(track: $0, previous: $0.baseline(days: days, asOf: asOf)) }.sorted {
            if $0.delta != $1.delta { return ($0.delta ?? .min) > ($1.delta ?? .min) }
            return $0.id < $1.id
        }
    }

    struct Detail: Identifiable {
        let file: GrowthFile
        let delta: Int64?
        var id: String { file.path }
    }
    static func details(current: [GrowthFile], previous: [GrowthFile], truncated: Bool) -> [Detail] {
        let lookup = Dictionary(uniqueKeysWithValues: previous.map { ($0.path, $0.bytes) })
        return current.map { item in
            let before = lookup[item.path] ?? (truncated ? nil : 0)
            return Detail(file: item, delta: before.map { item.bytes - $0 })
        }.sorted {
            if $0.delta != $1.delta { return ($0.delta ?? .min) > ($1.delta ?? .min) }
            if $0.file.bytes != $1.file.bytes { return $0.file.bytes > $1.file.bytes }
            return $0.id < $1.id
        }
    }
}

enum GrowthError: LocalizedError {
    case overlap, capacity, locked
    var errorDescription: String? {
        switch self {
        case .overlap: return "请选择独立项目文件夹。已添加的目录及其父、子目录会重复计量。"
        case .capacity: return "最多同时观察 16 个项目。请先移除一个已观察项目。"
        case .locked: return "增长记录暂时无法读写，请稍后重试。"
        }
    }
}

struct GrowthStore {
    let folder: URL
    static let local = Self(folder: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("Luma/Growth", isDirectory: true))

    func read() throws -> GrowthHistory { try access(mutate: nil) }

    /// Writers publish the entire snapshot with an atomic rename. Readers of an already
    /// published snapshot need neither a lock file nor a newly-created support directory.
    func readPublishedSnapshot() throws -> GrowthHistory {
        let location = folder.appendingPathComponent("observations-v1.json")
        do { return try JSONDecoder().decode(GrowthHistory.self, from: Data(contentsOf: location)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return GrowthHistory() }
    }

    @discardableResult
    func update(_ mutation: (inout GrowthHistory) throws -> Void) throws -> GrowthHistory {
        try withoutActuallyEscaping(mutation) { try access(mutate: $0) }
    }

    private func access(mutate: ((inout GrowthHistory) throws -> Void)?) throws -> GrowthHistory {
        let fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = open(folder.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw GrowthError.locked }
        defer { close(lock) }
        let mode = mutate == nil ? LOCK_SH : LOCK_EX
        guard flock(lock, mode) == 0 else { throw GrowthError.locked }
        defer { flock(lock, LOCK_UN) }
        let location = folder.appendingPathComponent("observations-v1.json")
        var state: GrowthHistory
        do { state = try JSONDecoder().decode(GrowthHistory.self, from: Data(contentsOf: location)) }
        catch let failure as CocoaError where failure.code == .fileReadNoSuchFile { state = GrowthHistory() }
        if let mutate {
            try mutate(&state)
            try JSONEncoder().encode(state).write(to: location, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: location.path)
        }
        return state
    }
}
