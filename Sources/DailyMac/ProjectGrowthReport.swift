import Foundation

/// Only the requested tracked project's aggregate data crosses the CLI/MCP boundary.
enum ProjectGrowthReport {
    struct Result: Encodable {
        let days: Int
        let status: String
        var observedAt: Date?
        var measuredBytes: Int64?
        var baselineAt: Date?
        var baselineBytes: Int64?
        var changeBytes: Int64?
    }

    static func read(project: String, days: Int, store: GrowthStore = .local, now: Date = Date()) throws -> Result {
        guard project.hasPrefix("/"), !project.contains("\0"), [1, 7, 30].contains(days) else {
            throw CocoaError(.fileReadInvalidFileName)
        }
        let canonical = URL(fileURLWithPath: project).standardizedFileURL.resolvingSymlinksInPath().path
        let history = try store.readPublishedSnapshot()
        guard history.projects.contains(canonical) else { return Result(days: days, status: "untracked") }
        let scope = GrowthScope(kind: .project, key: canonical)
        guard let track = history.tracks[scope.id], let current = track.attempt else {
            return Result(days: days, status: "awaiting_sample")
        }
        guard current.complete else {
            return Result(days: days, status: "partial", observedAt: current.time, measuredBytes: current.bytes)
        }
        guard let previous = track.baseline(days: days, asOf: now) else {
            return Result(days: days, status: "awaiting_baseline", observedAt: current.time, measuredBytes: current.bytes)
        }
        return Result(days: days, status: "measured", observedAt: current.time, measuredBytes: current.bytes,
                      baselineAt: previous.time, baselineBytes: previous.bytes, changeBytes: current.bytes - previous.bytes)
    }
}
