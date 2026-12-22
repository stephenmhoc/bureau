import BureauCore
import Foundation
import GhostKit

/// What's made of a note's Markdown on its way to a site.
enum PublishText {
    /// The note's own images and files a text refers to anywhere: they're on Bureau's server, where no reader can go.
    static func attachments(in markdown: String) -> [UUID] { AttachmentLink.ids(in: markdown) }

    /// - Parameter urls: where the images are on the site.
    static func replacingImages(_ urls: [UUID: URL], in markdown: String) -> String {
        urls.reduce(markdown) { text, image in
            // A bracket would end the Markdown link early.
            let url = image.value.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            return text.replacingOccurrences(of: AttachmentLink.url(image.key), with: url, options: .caseInsensitive)
        }
    }

    /// Whether anything in it still leads to somewhere in Bureau. Words about such an address are only words.
    static func leadsToBureau(_ markdown: String) -> Bool {
        guard markdown.range(of: "bureau:", options: .caseInsensitive) != nil else { return false }
        let outline = MarkdownOutline(markdown)
        return (outline.links + outline.images).contains { $0.url.lowercased().hasPrefix("bureau:") }
            || markdown.firstMatch(of: /(?:src|srcset|href)\s*=\s*["']?\s*bureau:/.ignoresCase()) != nil
            || !attachments(in: markdown).isEmpty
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
