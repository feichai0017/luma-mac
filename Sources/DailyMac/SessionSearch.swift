import Foundation
import SwiftUI

struct SessionNeedle: Equatable {
    let text: String
    let sensitive: Bool
    func range(in string: String, from start: String.Index? = nil) -> Range<String.Index>? {
        guard !text.isEmpty else { return nil }
        return string.range(of: text, options: sensitive ? [] : [.caseInsensitive],
                            range: (start ?? string.startIndex)..<string.endIndex)
    }
    func snippet(_ string: String, _ hit: Range<String.Index>) -> String {
        let begin = string.index(hit.lowerBound, offsetBy: -32, limitedBy: string.startIndex) ?? string.startIndex
        let end = string.index(hit.upperBound, offsetBy: 48, limitedBy: string.endIndex) ?? string.endIndex
        return (begin > string.startIndex ? "…" : "") + String(string[begin..<end]) + (end < string.endIndex ? "…" : "")
    }
    func highlighted(_ text: String) -> AttributedString {
        var result = AttributedString()
        var pos = text.startIndex
        for _ in 0..<64 {
            guard let hit = range(in: text, from: pos), hit.upperBound > pos else { break }
            result += AttributedString(String(text[pos..<hit.lowerBound]))
            var fragment = AttributedString(String(text[hit]))
            fragment.backgroundColor = .yellow.opacity(0.38)
            fragment.inlinePresentationIntent = .stronglyEmphasized
            result += fragment
            pos = hit.upperBound
        }
        result += AttributedString(String(text[pos...]))
        return result
    }
}

struct SessionHit {
    let needle: SessionNeedle
    let page: Int
    let message: Int
    let snippet: String
    let localCursors: [SessionLibrary.Cursor]
}

enum SessionFind {
    struct Result { var hits: [String: SessionHit] = [:]; var checked = 0; var omitted = 0 }
    static func search(_ rows: [SessionTarget], needle: SessionNeedle, scope: SessionSearchScope,
                       home: URL = FileManager.default.homeDirectoryForCurrentUser,
                       environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Result {
        var result = Result()
        guard !needle.text.isEmpty else { return result }
        for row in rows {
            try Task.checkCancellation()
            var cursors = [SessionLibrary.Cursor()]
            var number = 0
            let opField: OpenCodeSessions.Field = switch scope { case .conversation: .conversation; case .arguments: .arguments; case .errors: .errors }
            while true {
                try Task.checkCancellation()
                let messages: [String], more: Bool
                var next: SessionLibrary.Cursor?
                do {
                    switch row {
                    case .local(let local):
                        let page = try SessionLibrary.page(local, from: cursors[number], home: home, scope: scope)
                        messages = page.messages; more = page.next != nil; next = page.next
                        result.omitted += page.omitted
                    case .openCode(let open):
                        let page = try OpenCodeSessions.page(id: open.id, number: number, home: home, environment: environment, field: opField)
                        messages = page.messages; more = page.more
                    }
                } catch is CancellationError { throw CancellationError() } catch { result.omitted += 1; break }
                if let index = messages.firstIndex(where: { needle.range(in: $0) != nil }),
                   let range = needle.range(in: messages[index]) {
                    result.hits[row.id] = SessionHit(needle: needle, page: number, message: index,
                                                     snippet: needle.snippet(messages[index], range), localCursors: cursors)
                    break
                }
                guard more else { break }
                if let next { cursors.append(next) }
                number += 1
            }
            result.checked += 1
        }
        return result
    }
}

struct SessionSearchSnippet: View {
    let hit: SessionHit
    var body: some View {
        Text("第 \(hit.page + 1) 页  \(Text(hit.needle.highlighted(hit.snippet)))")
    }
}

struct SessionPageText: View {
    let messages: [String]
    let hit: SessionHit?
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(messages.indices, id: \.self) { i in
                        Group {
                            if let hit { Text(hit.needle.highlighted(messages[i])) }
                            else { Text(verbatim: messages[i]) }
                        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).id(i)
                        Divider()
                    }
                }
            }.onAppear {
                if let hit {
                    let row = messages.indices.contains(hit.message) && hit.needle.range(in: messages[hit.message]) != nil
                        ? hit.message : messages.firstIndex { hit.needle.range(in: $0) != nil }
                    if let row { proxy.scrollTo(row, anchor: .top) }
                }
            }
        }
    }
}

struct SessionProjectTools: View {
    let projects: [String]
    @Binding var filter: String
    @Binding var group: Bool
    var body: some View {
        HStack(spacing: 10) {
            Picker("项目", selection: $filter) {
                Text("全部项目").tag("*")
                ForEach(projects, id: \.self) { path in
                    Text(Self.label(path)).tag(path)
                }
            }.frame(maxWidth: 310)
            Toggle("按项目分组", isOn: $group).toggleStyle(.checkbox)
        }
    }
    static func label(_ path: String) -> String {
        path == "" ? "未记录项目" : path == "?" ? "尚未读取项目" : path
    }
}

struct SessionGroup<Row: Identifiable>: Identifiable {
    let project: String
    let rows: [Row]
    var id: String { project }
    static func group(_ rows: [Row], project: (Row) -> String, grouped: Bool) -> [Self] {
        guard grouped else { return [.init(project: "*", rows: rows)] }
        return Dictionary(grouping: rows, by: project).sorted { $0.key < $1.key }.map { .init(project: $0.key, rows: $0.value) }
    }
}
