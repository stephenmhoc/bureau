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
        let outline = MarkdownOutline(markdown)
        return (outline.links + outline.images).contains { $0.url.lowercased().hasPrefix("bureau:") }
            || tags(in: outline.html.joined()).contains { $0.attributes.contains { decoded($0.1).filter { !$0.isWhitespace }.lowercased().contains("bureau://") } }
            || !attachments(in: markdown).isEmpty
    }

    /// The first thing in a text that can run or bring in something of its own on the page: a script, a frame, an `onclick`
    /// or a `javascript:` link. Nil when there's none.
    static func activeHTML(in markdown: String) -> String? {
        let outline = MarkdownOutline(markdown)
        // Each bit alone, and all together, since a browser reads an attribute left open in one on into the next.
        for html in outline.html + [outline.html.joined()] {
            for tag in tags(in: html) {
                if activeTags.contains(tag.name) { return "<\(tag.name)>" }
                for (name, value) in tag.attributes {
                    if name.count > 2, name.hasPrefix("on") || name == "srcdoc" || name == "formaction" { return name + "=" }
                    let value = decoded(value).filter { !$0.isWhitespace }.lowercased()
                    if let scheme = schemes.first(where: value.contains) ?? activeData(value) { return scheme }
                }
            }
        }
        for link in outline.links + outline.images {
            let url = decoded(link.url).filter { !$0.isWhitespace }.lowercased()
            if let scheme = schemes.first(where: url.hasPrefix) ?? activeData(url) { return scheme }
        }
        return nil
    }

    private static let schemes = ["javascript:", "vbscript:"]
    /// A `data:` address can hold a page. Only plain pictures can't do anything.
    private static func activeData(_ url: String) -> String? {
        url.hasPrefix("data:") && !["png", "jpeg", "gif", "webp"].contains { url.hasPrefix("data:image/\($0)") } ? "data:" : nil
    }
    private static let activeTags: Set<String> = ["script", "iframe", "frame", "object", "embed", "applet", "base", "meta", "link", "form", "portal", "style"]

    /// The tags in a bit of HTML with their attributes, as a browser would take them apart. One inside another's attribute counts too.
    private static func tags(in html: String) -> [(name: String, attributes: [(String, String)])] {
        // Without control characters, which a browser may skip.
        let c = html.unicodeScalars.map { $0.value < 32 ? " " : $0 }
        func isSpace(_ i: Int) -> Bool { c[i] == " " }
        var out: [(String, [(String, String)])] = []
        for start in c.indices where c[start] == "<" && start + 1 < c.count && c[start + 1].properties.isAlphabetic {
            var i = start + 1
            func take(until stop: (Int) -> Bool) -> String {
                var s = String.UnicodeScalarView()
                while i < c.count, !stop(i) { s.append(c[i]); i += 1 }
                return String(s)
            }
            let name = take { isSpace($0) || c[$0] == "/" || c[$0] == ">" }.lowercased()
            var attributes: [(String, String)] = []
            while true {
                while i < c.count, isSpace(i) || c[i] == "/" { i += 1 }
                guard i < c.count, c[i] != ">" else { break }
                let from = i, key = take { isSpace($0) || c[$0] == "/" || c[$0] == ">" || (c[$0] == "=" && $0 > from) }.lowercased()
                while i < c.count, isSpace(i) { i += 1 }
                var value = ""
                if i < c.count, c[i] == "=" {
                    i += 1
                    while i < c.count, isSpace(i) { i += 1 }
                    if i < c.count, c[i] == "\"" || c[i] == "'" {
                        let quote = c[i]
                        i += 1
                        value = take { c[$0] == quote }
                        i += 1
                    } else { value = take { isSpace($0) || c[$0] == ">" } }
                }
                attributes.append((key, value))
            }
            out.append((name, attributes))
        }
        return out
    }

    private static func decoded(_ html: String) -> String {
        var out = html.replacing(/&#(x[0-9a-f]+|[0-9]+);?/.ignoresCase()) { m in
            let digits = m.output.1.lowercased(), code = digits.hasPrefix("x") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return code.flatMap(Unicode.Scalar.init).map { String(Character($0)) } ?? ""
        }
        for (name, character) in ["&colon;": ":", "&tab;": "", "&newline;": "", "&lpar;": "(", "&sol;": "/"] { out = out.replacingOccurrences(of: name, with: character, options: .caseInsensitive) }
        return String(String.UnicodeScalarView(out.unicodeScalars.filter { $0.value >= 32 || $0 == "\n" || $0 == "\t" || $0 == "\r" }))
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
        // Only ever words, never HTML.
        let title = title.split(whereSeparator: \.isWhitespace).joined(separator: " ").replacing(/[\[\]\\]/) { "\\\($0.output)" }.replacingOccurrences(of: "<", with: "&lt;")
        let link = "[\(title.isEmpty ? url.host() ?? "Link" : title)](\(url.absoluteString))", first = firstParagraph(body)
        return first.isEmpty ? link : "\(link)\n\n\(first)"
    }
}
