import Foundation

/// What another app shared, as a to-do: the page's title as its title, and the link and any selected text as its
/// notes. It comes from outside, so it's only ever text, and its links are only ones a browser or an app would open.
nonisolated struct SharedItem: Equatable, Sendable {
    var title: String
    var notes: String

    /// - Parameters:
    ///   - title: the page's title, when the app gave one.
    ///   - text: the text shared, or selected on the page.
    init(title: String?, url: URL?, text: String?) {
        let url = url.flatMap { ["", "file", "javascript", "data", "blob", "about", "bureau"].contains($0.scheme?.lowercased() ?? "") ? nil : $0 }
        let link = url.map { AppLink.clean($0.absoluteString, limit: AppLink.longestNotes, lines: false) }
        var name = AppLink.clean(title ?? "", limit: AppLink.longestTitle, lines: false)
        var text = AppLink.clean(text ?? "", limit: AppLink.longestNotes, lines: true)
        // Some apps share the link, or the title again, as text.
        if text == link || text == name { text = "" }
        if name.isEmpty, !text.isEmpty {
            // Text on its own: its first line names the to-do, and the rest are notes.
            let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true)
            let first = String(lines[0]).trimmingCharacters(in: .whitespaces)
            if first.count <= 120 {
                name = first
                text = lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            } else {
                // A paragraph: the start of it, cut at a word, and all of it in the notes.
                let start = first.prefix(80)
                name = String(start[..<(start.lastIndex(of: " ") ?? start.endIndex)]) + "…"
            }
        }
        if name.isEmpty { name = url?.host() ?? "" }
        self.title = name
        notes = [link ?? "", text].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}
