import Foundation
import GhostKit

/// What's made of a note's Markdown on its way to a site.
enum PublishText {
    private static var image: Regex<(Substring, Substring)> { /bureau:\/\/attachment\/([0-9A-Fa-f-]{36})/.ignoresCase() }

    /// The note's own images, which are on Bureau's server and have to be put on the site.
    static func attachments(in markdown: String) -> [UUID] {
        var seen: Set<UUID> = []
        return MarkdownOutline(markdown).images.compactMap { $0.url.wholeMatch(of: image).flatMap { UUID(uuidString: String($0.output.1)) } }
            .filter { seen.insert($0).inserted }
    }

    static func replacingImage(_ id: UUID, with url: URL, in markdown: String) -> String {
        markdown.replacingOccurrences(of: "bureau://attachment/\(id.uuidString)", with: url.absoluteString, options: .caseInsensitive)
    }

    /// The first paragraph of ordinary writing: not a heading, list, table, quote, picture or code.
    static func firstParagraph(_ markdown: String) -> String {
        var inCode = false, lines: [Substring] = []
        for line in markdown.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { inCode.toggle(); if lines.isEmpty { continue } else { break } }
            if inCode { continue }
            let isOther = t.isEmpty || line.hasPrefix("    ") || t.hasPrefix("|") || t.hasPrefix(">") || t.hasPrefix("![")
                || t.firstMatch(of: /^(#{1,6}\s|[-+*]\s|\d+[.)]\s|([-*_]\s*){3,}$)/) != nil
            if !isOther { lines.append(line) } else if !lines.isEmpty { break }
        }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func link(to url: URL, title: String, body: String) -> String {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines).replacing(/[\[\]\\]/) { "\\\($0.output)" }
        let link = "[\(title.isEmpty ? url.host() ?? "Link" : title)](\(url.absoluteString))", first = firstParagraph(body)
        return first.isEmpty ? link : "\(link)\n\n\(first)"
    }
}
