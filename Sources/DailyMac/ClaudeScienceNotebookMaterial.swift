import Foundation

/// A read-only nbformat 4 view. Outputs, display bundles, attachments, and metadata are never imported.
struct ClaudeScienceNotebookMaterial {
    enum Issue: LocalizedError {
        case format, empty, tooLarge
        var errorDescription: String? {
            switch self {
            case .format: return "请选择有效的 nbformat 4 Notebook（.ipynb，最大 4 MiB）。如拿到 ZIP，请先解压。"
            case .empty: return "这份 Notebook 没有可引用的代码或 Markdown 单元。"
            case .tooLarge: return "这条引用和现有草稿合计过长，请减少选中的材料或缩短草稿。"
            }
        }
    }
    struct Cell: Identifiable {
        let id: Int
        let isCode: Bool
        let text: String
        var label: String { "第 \(id + 1) 单元 · " + (isCode ? "代码" : "Markdown") }
        var preview: String { String(text.prefix(600)) }
    }
    private struct Document: Decodable {
        struct Source: Decodable {
            let cell_type: String
            let source: Lines?
        }
        struct Lines: Decodable {
            let string: String
            init(from decoder: Decoder) throws {
                let c = try decoder.singleValueContainer()
                if let s = try? c.decode(String.self) { string = s }
                else { string = try c.decode([String].self).joined() }
            }
        }
        let nbformat: Int
        let cells: [Source]
    }

    let cells: [Cell]
    let skipped: Int
    init(_ file: URL) throws {
        guard file.pathExtension.lowercased() == "ipynb",
              let bytes = try? ClaudeScienceSession.read(file, limit: 4 << 20),
              let doc = try? JSONDecoder().decode(Document.self, from: bytes),
              doc.nbformat == 4, doc.cells.count <= 4_096 else { throw Issue.format }
        let visible: [Cell] = doc.cells.enumerated().compactMap { position, cell in
            guard ["code", "markdown"].contains(cell.cell_type), let s = cell.source?.string, !s.isEmpty,
                  s.utf8.count <= 96 << 10,
                  !s.unicodeScalars.contains(where: { $0.value == 0 || ($0.value < 32 && ![9,10,13].contains($0.value)) }) else { return nil }
            return Cell(id: position, isCode: cell.cell_type == "code", text: s)
        }
        guard !visible.isEmpty else { throw Issue.empty }
        cells = visible
        skipped = doc.cells.count - visible.count
    }

    func adding(_ id: Int, to draft: String) throws -> String {
        guard let cell = cells.first(where: { $0.id == id }) else { throw Issue.empty }
        let ref = "\n\n【Notebook · " + cell.label + "】\n" + cell.text + "\n【材料结束】\n"
        guard draft.utf8.count + ref.utf8.count <= 131_072 else { throw Issue.tooLarge }
        return draft + ref
    }
}
