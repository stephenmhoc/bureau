import cmark_gfm
import cmark_gfm_extensions

/// The parts of a Markdown text that can go wrong on the way to a site: its links, images and tables, read by the same
/// parser that renders it, so code samples and escapes count as what they are.
public struct MarkdownOutline: Sendable, Equatable {
    public struct Target: Sendable, Equatable {
        /// The link's words, or the image's description.
        public var text: String
        public var url: String
    }

    public private(set) var links: [Target] = []
    public private(set) var images: [Target] = []
    public private(set) var tables = 0
    /// Bits of text that look like a link that was never finished, such as "[here](https://example.com".
    public private(set) var brokenLinks: [String] = []
    /// Bits of HTML, which go to the site as they are.
    public private(set) var html: [String] = []

    public init(_ markdown: String) {
        MarkdownRenderer.parse(markdown) { document in
            guard let iterator = cmark_iter_new(document) else { return }
            defer { cmark_iter_free(iterator) }
            // Neighbouring runs of plain text are looked at together, since the parser splits them at brackets.
            var plain = "", linkDepth = 0
            while true {
                let event = cmark_iter_next(iterator)
                if event == CMARK_EVENT_DONE { break }
                guard let node = cmark_iter_get_node(iterator) else { continue }
                let type = String(cString: cmark_node_get_type_string(node)), entering = event == CMARK_EVENT_ENTER
                switch type {
                case "link", "image":
                    if entering {
                        let target = Target(text: Self.text(in: node), url: cmark_node_get_url(node).map { String(cString: $0) } ?? "")
                        if type == "link" { links.append(target) } else { images.append(target) }
                    }
                    linkDepth += entering ? 1 : -1
                case "table": if entering { tables += 1 }
                case "text": if linkDepth == 0 { plain += cmark_node_get_literal(node).map { String(cString: $0) } ?? "" }
                case "paragraph", "heading", "table_cell":
                    if !entering {
                        brokenLinks += Self.unfinished(in: plain)
                        plain = ""
                    }
                case "html_block", "html_inline":
                    if let literal = cmark_node_get_literal(node) { html.append(String(cString: literal)) }
                    plain += " "
                case "code": plain += " "
                default: break
                }
            }
        }
    }

    private static func text(in node: UnsafeMutablePointer<cmark_node>) -> String {
        var out = "", child = cmark_node_first_child(node)
        while let c = child {
            out += cmark_node_get_literal(c).map { String(cString: $0) } ?? text(in: c)
            child = cmark_node_next(c)
        }
        return out
    }

    private static func unfinished(in text: String) -> [String] {
        text.matches(of: /\[([^\[\]]+)\]\(/).map { String($0.output.1) }
    }
}
