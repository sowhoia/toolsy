import Foundation

/// Something a tool found for the search of the whole app, and what choosing it does.
struct ToolMatch: Identifiable {
    /// Unique among those of its tool.
    let id: String
    let title: String
    var detail = ""
    let symbol: String
    let choose: () -> Void

    /// A line that begins a little before what was found, however deep in a long text that is.
    nonisolated static func excerpt(of text: String, around query: String) -> String? {
        let words = [Substring(query)] + query.split(whereSeparator: \.isWhitespace)
        guard let found = words.lazy.compactMap({ text.localizedStandardRange(of: $0) }).first else { return nil }
        var lead = text[..<found.lowerBound].suffix(12)
        let rest = text[found.lowerBound...].prefix(160)
        // Not from the middle of a word.
        if lead.startIndex != text.startIndex, let space = lead.firstIndex(where: \.isWhitespace) { lead = lead[space...] }
        let line = (lead + rest).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return lead.startIndex == text.startIndex ? line : "…" + line
    }
}
