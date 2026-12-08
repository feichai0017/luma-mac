import Darwin
import Foundation

@main struct GrowthSmoke {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("luma-growth-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let store = GrowthStore(folder: root.appendingPathComponent("state"))
        let home = root.appendingPathComponent("home", isDirectory: true)
        let repo = home.appendingPathComponent("project", isDirectory: true)
        let build = repo.appendingPathComponent("build", isDirectory: true)
        let other = repo.appendingPathComponent("logs", isDirectory: true)
        for item in [build, other] { try fm.createDirectory(at: item, withIntermediateDirectories: true) }
        let original = build.appendingPathComponent("artifact.tar")
        let alias = other.appendingPathComponent("alias")
        try Data(repeating: 12, count: 128 * 1024).write(to: original)
        try fm.linkItem(at: original, to: alias)
        try fm.createSymbolicLink(at: repo.appendingPathComponent("outside"), withDestinationURL: root)
        let canonical = repo.resolvingSymlinksInPath()
        let scope = GrowthScope(kind: .project, key: canonical.path)
        let agent = GrowthScope(kind: .agent, key: "codex")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let unknown = try ProjectGrowthReport.read(project: repo.path, days: 7, store: store, now: now)
        precondition(unknown.status == "untracked" && !fm.fileExists(atPath: store.folder.path))
        let state = try store.update { try $0.addProject(repo); $0.setAgents(true) }
        precondition(state.projects == [canonical.path])
        do { try store.update { try $0.addProject(build) }; preconditionFailure("nested root") } catch GrowthError.overlap {}
        let baseline = try GrowthScanner.sample(scope, home: home, now: now)
        var statInfo = stat()
        precondition(lstat(original.path, &statInfo) == 0)
        precondition(baseline.complete && baseline.fileCount == 1 && baseline.bytes == Int64(statInfo.st_blocks) * 512)
        precondition(baseline.files.first?.path == "build/artifact.tar")
        let absent = try GrowthScanner.sample(agent, home: home, now: now)
        let first = try store.update { $0.apply([(scope, baseline), (agent, absent)], at: now) }
        precondition(first.ranked(days: 7, asOf: now).first?.delta == nil && first.tracks.count == 1)
        let firstQuery = try ProjectGrowthReport.read(project: repo.path, days: 7, store: store, now: now)
        precondition(firstQuery.status == "awaiting_baseline" && firstQuery.changeBytes == nil)
        let newFile = other.appendingPathComponent("new.bin")
        try Data(repeating: 251, count: 512 * 1024).write(to: newFile)
        let later = now.addingTimeInterval(60)
        let next = try GrowthScanner.sample(scope, home: home, now: later)
        let codex = home.appendingPathComponent(".codex")
        try fm.createDirectory(at: codex, withIntermediateDirectories: true)
        let sessions = codex.appendingPathComponent("sessions")
        try fm.createDirectory(at: sessions, withIntermediateDirectories: true)
        try fm.linkItem(at: newFile, to: sessions.appendingPathComponent("0001.jsonl"))
        try fm.createSymbolicLink(at: codex.appendingPathComponent("tmp"), withDestinationURL: repo)
        let agentBefore = try GrowthScanner.sample(agent, home: home, now: later)
        precondition(agentBefore.fileCount == 1)
        precondition(lstat(newFile.path, &statInfo) == 0)
        let delta = Int64(statInfo.st_blocks) * 512
        let second = try store.update { $0.apply([(scope, next), (agent, agentBefore)], at: later) }
        let top = second.ranked(days: 7, asOf: later).first!
        precondition(top.id == scope.id && top.delta == delta)
        let measured = try ProjectGrowthReport.read(project: repo.path, days: 7, store: store, now: later)
        precondition(measured.status == "measured" && measured.changeBytes == delta && measured.baselineAt == now)
        let detail = GrowthHistory.details(current: next.files, previous: baseline.files, truncated: false)
        precondition(detail.first?.file.path == "logs/new.bin" && detail.first?.delta == delta)
        precondition(GrowthHistory.details(current: next.files, previous: [], truncated: true).allSatisfy { $0.delta == nil })
        let repeated = try store.update { $0.apply([(scope, next)], at: later) }
        precondition(repeated.tracks[scope.id]?.samples.count == 2)
        let limit = try GrowthScanner.sample(scope, home: home, now: later.addingTimeInterval(1), maxEntries: 2)
        precondition(!limit.complete)
        let partial = try store.update { $0.apply([(scope, limit)], at: limit.time) }
        precondition(partial.tracks[scope.id]?.samples.count == 2 && partial.tracks[scope.id]?.baseline(days: 7, asOf: limit.time) == nil)
        let tomorrow = later.addingTimeInterval(86400)
        let again = try GrowthScanner.sample(scope, home: home, now: tomorrow)
        let recovered = try store.update { $0.apply([(scope, again)], at: tomorrow) }
        precondition(recovered.ranked(days: 7, asOf: tomorrow).first?.delta == delta)
        try fm.moveItem(at: repo, to: home.appendingPathComponent("old-project"))
        try fm.createDirectory(at: repo, withIntermediateDirectories: false)
        let newRoot = try GrowthScanner.sample(scope, home: home, now: tomorrow.addingTimeInterval(1))
        let replaced = try store.update { $0.apply([(scope, newRoot)], at: newRoot.time) }
        precondition(replaced.tracks[scope.id]?.samples.count == 1 && replaced.tracks[scope.id]?.baseline(days: 7, asOf: newRoot.time) == nil)
        try store.update { $0.remove(scope); $0.setAgents(false) }
        let empty = try store.read()
        precondition(empty.tracks.isEmpty && empty.projects.isEmpty && !empty.agentsEnabled)
        try Data("invalid".utf8).write(to: store.folder.appendingPathComponent("observations-v1.json"))
        do { _ = try store.update { $0.setAgents(true) }; preconditionFailure("overwrote unreadable history") } catch is DecodingError {}
        print("PASS daily baselines, project and Agent allocated sizes, hard links, deltas, bounded coverage, restart, root replacement, removal and corrupt-history preservation")
    }
}
