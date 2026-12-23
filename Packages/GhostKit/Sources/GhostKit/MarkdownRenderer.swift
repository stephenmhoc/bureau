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

    /// The same for a page someone else may have written, which must only ever be read: HTML in it is words, as it is in a note,
    /// and links that could run something lead nowhere. Lines end where they were ended.
    static func inertHTML(from markdown: String) -> String {
        var out = ""
        parse(markdown) { document, parser in
            var raw: [UnsafeMutablePointer<cmark_node>] = []
            if let walk = cmark_iter_new(document) {
                defer { cmark_iter_free(walk) }
                while case let event = cmark_iter_next(walk), event != CMARK_EVENT_DONE {
                    guard event == CMARK_EVENT_ENTER, let node = cmark_iter_get_node(walk) else { continue }
                    if [CMARK_NODE_HTML_BLOCK, CMARK_NODE_HTML_INLINE].contains(cmark_node_get_type(node)) { raw.append(node) }
                }
            }
            for node in raw {
                let isBlock = cmark_node_get_type(node) == CMARK_NODE_HTML_BLOCK
                guard let words = cmark_node_new(CMARK_NODE_TEXT) else { continue }
                var new = words
                if isBlock, let paragraph = cmark_node_new(CMARK_NODE_PARAGRAPH) {
                    cmark_node_set_literal(words, String(cString: cmark_node_get_literal(node)).trimmingCharacters(in: .whitespacesAndNewlines))
                    cmark_node_append_child(paragraph, words)
                    new = paragraph
                } else { cmark_node_set_literal(words, cmark_node_get_literal(node)) }
                if cmark_node_replace(node, new) == 1 { cmark_node_free(node) } else { cmark_node_free(new) }
            }
            // Without CMARK_OPT_UNSAFE, anything of the kind that's left is taken out.
            guard let html = cmark_render_html(document, CMARK_OPT_FOOTNOTES | CMARK_OPT_HARDBREAKS, cmark_parser_get_syntax_extensions(parser)) else { return }
            defer { free(html) }
            out = String(cString: html)
        }
        return out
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
