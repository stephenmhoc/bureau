import Foundation
import cmark_gfm
import cmark_gfm_extensions

/// CommonMark + GitHub extensions (tables, strikethrough, autolinks, task lists) → HTML.
/// Raw HTML passes through (it's the author's own content) and quotes and dashes stay as they were written.
enum MarkdownRenderer {
    private static let extensions = ["table", "strikethrough", "autolink", "tasklist"]

    static func html(from markdown: String) -> String {
        var out = ""
        parse(markdown) { document, parser in
            guard let html = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser)) else { return }
            defer { free(html) }
            out = String(cString: html)
        }
        return out
    }

    private static func isInLink(_ node: UnsafeMutablePointer<cmark_node>) -> Bool {
        var up = cmark_node_parent(node)
        while let node = up {
            if cmark_node_get_type(node) == CMARK_NODE_LINK { return true }
            up = cmark_node_parent(node)
        }
        return false
    }

    /// The same for a page someone else may have written, which must only ever be read: HTML in it is words, as it is in a note
    /// (but for `<br>`, a new line in a table's cell), and `target` says what each link and image comes to. Lines end where
    /// they were ended.
    static func inertHTML(from markdown: String, target: (InertTarget.Source) -> InertTarget) -> String {
        var out = ""
        parse(markdown) { document, parser in
            var nodes: [UnsafeMutablePointer<cmark_node>] = []
            guard let walk = cmark_iter_new(document) else { return }
            while case let event = cmark_iter_next(walk), event != CMARK_EVENT_DONE {
                guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(walk) else { continue }
                if [CMARK_NODE_HTML_BLOCK, CMARK_NODE_HTML_INLINE, CMARK_NODE_LINK, CMARK_NODE_IMAGE].contains(cmark_node_get_type(node)) { nodes.append(node) }
            }
            cmark_iter_free(walk)
            // From the inside out, so an image in a link is dealt with before the link.
            for node in nodes.reversed() {
                switch cmark_node_get_type(node) {
                case CMARK_NODE_HTML_BLOCK: replace(node, with: paragraph(literal(node)))
                case CMARK_NODE_HTML_INLINE:
                    let isBreak = literal(node).range(of: #"^<br\s*/?>$"#, options: [.regularExpression, .caseInsensitive]) != nil
                    // A cell takes no break of cmark's own, so it's a character that means one until it's rendered.
                    replace(node, with: text(isBreak ? "\u{2028}" : literal(node)))
                default:
                    let isImage = cmark_node_get_type(node) == CMARK_NODE_IMAGE, words = words(in: node)
                    switch target(InertTarget.Source(url: cmark_node_get_url(node).map { String(cString: $0) } ?? "", words: words, isImage: isImage)) {
                    case .to(let url): cmark_node_set_url(node, url)
                    // A picture that is a link already stays the words of that one: links can't hold links.
                    case .link(_, let words) where isImage && isInLink(node): replace(node, with: text(words))
                    case .link(let url, let words):
                        let link = cmark_node_new(CMARK_NODE_LINK)
                        cmark_node_set_url(link, url)
                        cmark_node_append_child(link, text(words))
                        replace(node, with: link)
                    case .words(let words): replace(node, with: text(words))
                    }
                }
            }
            // Without CMARK_OPT_UNSAFE, anything of the kind that's left is taken out.
            guard let html = cmark_render_html(document, CMARK_OPT_FOOTNOTES | CMARK_OPT_HARDBREAKS, cmark_parser_get_syntax_extensions(parser)) else { return }
            defer { free(html) }
            out = String(cString: html).replacingOccurrences(of: "\u{2028}", with: "<br />\n")
        }
        return out
    }

    private static func literal(_ node: UnsafeMutablePointer<cmark_node>) -> String { cmark_node_get_literal(node).map { String(cString: $0) } ?? "" }

    private static func words(in node: UnsafeMutablePointer<cmark_node>) -> String {
        var out = "", child = cmark_node_first_child(node)
        while let c = child {
            out += literal(c) + words(in: c)
            child = cmark_node_next(c)
        }
        return out
    }

    private static func text(_ words: String) -> UnsafeMutablePointer<cmark_node>? {
        let node = cmark_node_new(CMARK_NODE_TEXT)
        cmark_node_set_literal(node, words)
        return node
    }

    private static func paragraph(_ words: String) -> UnsafeMutablePointer<cmark_node>? {
        let node = cmark_node_new(CMARK_NODE_PARAGRAPH)
        for (i, line) in words.trimmingCharacters(in: .newlines).components(separatedBy: "\n").enumerated() {
            if i > 0 { cmark_node_append_child(node, cmark_node_new(CMARK_NODE_LINEBREAK)) }
            cmark_node_append_child(node, text(line))
        }
        return node
    }

    /// What doesn't fit there is taken out, never left as it was.
    private static func replace(_ node: UnsafeMutablePointer<cmark_node>, with new: UnsafeMutablePointer<cmark_node>?) {
        if let new, cmark_node_replace(node, new) == 0 { cmark_node_free(new) }
        cmark_node_free(node)
    }

    /// Hands the parsed document to `body`, which mustn't keep it.
    static func parse(_ markdown: String, _ body: (UnsafeMutablePointer<cmark_node>) -> Void) { parse(markdown) { node, _ in body(node) } }

    /// Once, since cmark's own check for that isn't safe from two threads.
    private static let registered: Void = cmark_gfm_core_extensions_ensure_registered()

    private static let options = CMARK_OPT_UNSAFE | CMARK_OPT_FOOTNOTES

    private static func parse(_ markdown: String, _ body: (UnsafeMutablePointer<cmark_node>, UnsafeMutablePointer<cmark_parser>) -> Void) {
        _ = registered
        guard let parser = cmark_parser_new(options) else { return }
        defer { cmark_parser_free(parser) }
        for name in extensions {
            if let ext = cmark_find_syntax_extension(name) {
                cmark_parser_attach_syntax_extension(parser, ext)
            }
        }
        cmark_parser_feed(parser, markdown, markdown.utf8.count)
        guard let document = cmark_parser_finish(parser) else { return }
        defer { cmark_node_free(document) }
        body(document, parser)
    }
}

/// What a link or an image in someone else's text becomes in `EntryBuilder.inertHTML`.
public enum InertTarget: Sendable {
    public struct Source: Sendable { public var url: String, words: String, isImage: Bool }
    /// The same link or image, to an address that's safe: it isn't looked at again, beyond refusing scripts.
    case to(String)
    case link(String, words: String)
    case words(String)
}
