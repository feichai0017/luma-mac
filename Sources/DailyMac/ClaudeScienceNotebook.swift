import Darwin
import Foundation
import Combine

struct ClaudeScienceTurn: Codable, Identifiable, Equatable {
    var id = UUID()
    var date = Date()
    let question, answer, model, origin: String
    let track: GatewayTrack
    let effort: ClaudeScienceClient.Effort
    let incomplete: Bool
}

struct ClaudeScienceSession: Codable, Identifiable {
    var id = UUID()
    var title: String
    var turns: [ClaudeScienceTurn] = []

    private struct File: Codable {
        let lumaResearchVersion: Int
        let session: ClaudeScienceSession
    }
    private static let limit = 8 * 1024 * 1024

    func save(to file: URL) throws {
        let bytes = try JSONEncoder().encode(File(lumaResearchVersion: 1, session: self))
        guard bytes.count <= Self.limit else { throw ClaudeScienceClient.Issue.size }
        try ClaudeDesktopGatewayProfile.save(bytes, to: file)
    }

    static func open(_ file: URL) throws -> Self {
        let data = try read(file, limit: limit)
        guard let saved = try? JSONDecoder().decode(File.self, from: data), saved.lumaResearchVersion == 1 else { throw ClaudeScienceClient.Issue.file }
        var session = saved.session
        guard session.title.utf8.count <= 256, session.turns.count <= 256,
              Set(session.turns.map(\.id)).count == session.turns.count,
              session.turns.allSatisfy({ CPALocalAPI.validModel($0.model) && $0.origin.utf8.count <= 260 &&
                !$0.question.isEmpty && !$0.answer.isEmpty && $0.question.utf8.count <= 131_072 && $0.answer.utf8.count <= 2_097_152 }) else {
            throw ClaudeScienceClient.Issue.file
        }
        // Never replace a live thread or restore the destination/credential from a session file.
        session.id = UUID()
        return session
    }

    static func reference(_ file: URL) throws -> String {
        let data = try read(file, limit: 96 * 1024)
        guard let value = String(data: data, encoding: .utf8), !value.contains("\0") else { throw ClaudeScienceClient.Issue.file }
        return value
    }

    private static func read(_ file: URL, limit: Int) throws -> Data {
        guard file.isFileURL else { throw ClaudeScienceClient.Issue.file }
        let fd = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw ClaudeScienceClient.Issue.file }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              (1...Int64(limit)).contains(info.st_size), let data = try handle.read(upToCount: limit + 1),
              data.count == info.st_size else { throw ClaudeScienceClient.Issue.file }
        return data
    }
}

/// Preserve drafts and conversations across workspace navigation, but never store connection credentials here.
@MainActor final class ClaudeScienceNotebook: ObservableObject {
    static let shared = ClaudeScienceNotebook()
    @Published private(set) var sessions: [ClaudeScienceSession]
    @Published var selected: UUID
    @Published var drafts = [UUID: String]()
    @Published private(set) var lastClosed: ClaudeScienceSession?

    init() {
        let first = ClaudeScienceSession(title: "新会话")
        sessions = [first]
        selected = first.id
    }

    var current: ClaudeScienceSession { sessions.first { $0.id == selected } ?? sessions[0] }

    func add(_ session: ClaudeScienceSession = ClaudeScienceSession(title: "新会话")) {
        sessions.append(session)
        selected = session.id
    }

    func append(_ turn: ClaudeScienceTurn, to id: UUID) {
        guard let index = sessions.firstIndex(where: { $0.id == id }) else { return }
        if sessions[index].turns.isEmpty {
            sessions[index].title = String(turn.question.split(whereSeparator: \.isNewline).first?.prefix(32) ?? "研究会话")
        }
        sessions[index].turns.append(turn)
        if drafts[id] == turn.question { drafts[id] = nil }
    }

    func close() {
        if let previous = lastClosed { drafts[previous.id] = nil }
        lastClosed = current
        sessions.removeAll { $0.id == selected }
        if let next = sessions.last { selected = next.id } else { add() }
    }

    func reopen() {
        guard let session = lastClosed else { return }
        lastClosed = nil
        add(session)
    }
}
