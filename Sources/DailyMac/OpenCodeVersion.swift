import Foundation

enum OpenCodeVersion {
    /// OpenCode 1.x prints a bare version. The 2.x native CLI includes its name.
    static func major(_ output: String) -> Int? {
        var value = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("opencode ") { value.removeFirst("opencode ".count) }
        if value.hasPrefix("v") { value.removeFirst() }
        let supported = #"^[12]\.[0-9]+\.[0-9]+(?:[-+][A-Za-z0-9.\-]+)?$"#
        guard value.range(of: supported, options: .regularExpression) != nil else { return nil }
        return value.first?.wholeNumberValue
    }
}
