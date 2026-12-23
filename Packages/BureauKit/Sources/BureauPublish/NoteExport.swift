import BureauCore
import BureauKit
import Foundation
import GhostKit
import UniformTypeIdentifiers

/// A note on its way out of Bureau: as a page to print, share or keep, or as Markdown with its files beside it. Agents write
/// notes too, so nothing in one is trusted: a page has no scripts, and shows no image that isn't the note's own.
@MainActor
public enum NoteExport {
    public struct Page: Sendable {
        public var html: String
        /// Images that couldn't be had from this device or the server.
        public var missing: Int
    }

    /// Markdown, and the files it refers to by where they are beside it.
    public struct Markdown: Sendable {
        public var text: String
        public var files: [(path: String, data: Data)]
        public var missing: Int
    }

    public nonisolated static let folder = "Attachments"

    public static func page(_ note: Note, files: AttachmentStore?) async -> Page {
        let (pictures, missing) = await pictures(note, files)
        return Page(html: await html(title: RecordLink.withoutAddresses(note.title), body: RecordLink.shareable(note.body), page: note.page.flatMap { pictures[$0] }, pictures: pictures), missing: missing)
    }

    /// The HTML a copy gives, with the note's images in it, a handwritten one's page first.
    public static func text(_ note: Note, files: AttachmentStore?) async -> Page {
        let (pictures, missing) = await pictures(note, files)
        return Page(html: await text(title: RecordLink.withoutAddresses(note.title), body: RecordLink.shareable(note.body), page: note.page.flatMap { pictures[$0] }, pictures: pictures), missing: missing)
    }

    @concurrent private nonisolated static func text(title: String, body: String, page: String?, pictures: [UUID: String]) async -> String {
        var body = body, marks: [(mark: String, image: String)] = []
        // `RichText` has only words, so each image is one until it's HTML. Nobody could have guessed it.
        func mark(_ image: String) -> String {
            let mark = "image" + UUID().uuidString.replacingOccurrences(of: "-", with: "")
            marks.append((mark, "<img src=\"\(image)\">"))
            return mark
        }
        if let page { body = mark(page) + "\n\n" + body }
        for (id, image) in pictures {
            let mark = mark(image)
            body = body.replacingOccurrences(of: #"!\[[^\]\n]*\]\("# + NSRegularExpression.escapedPattern(for: AttachmentLink.url(id)) + #"\)"#, with: mark, options: [.regularExpression, .caseInsensitive])
        }
        let heading = title.isEmpty ? [] : [RichText.Block(.heading(1), [RichText.Run(title)])]
        var html = RichText(heading + RichText(markdown: body).blocks).html()
        for m in marks { html = html.replacingOccurrences(of: m.mark, with: m.image) }
        return html
    }

    private static func pictures(_ note: Note, _ files: AttachmentStore?) async -> ([UUID: String], missing: Int) {
        let ids = note.attachments
        var pictures: [UUID: String] = [:], missing = 0
        // All of them are in memory at once, so many are a little less sharp.
        let pixels = ids.count > 20 ? 1200 : 2048
        for id in ids {
            guard let a = files?.attachment(id) else { missing += 1; continue }
            guard a.isImage else { continue }
            guard let image = try? await files?.webImage(for: id, maxPixels: pixels) else { missing += 1; continue }
            pictures[id] = "data:\(image.mime);base64,\(image.data.base64EncodedString())"
        }
        return (pictures, missing)
    }

    @concurrent nonisolated static func html(title: String, body: String, page: String? = nil, pictures: [UUID: String]) async -> String {
        let content = EntryBuilder.inertHTML(fromMarkdown: body) { source in
            if let id = AttachmentLink.ids(in: source.url).first {
                if source.isImage { return pictures[id].map { .to($0) } ?? .words("[\(source.words.isEmpty ? "Image" : source.words): not available]") }
                return .words(source.words)
            }
            let scheme = URL(string: source.url)?.scheme?.lowercased()
            guard let scheme, ["http", "https", "mailto", "tel"].contains(scheme) else { return .words(source.words) }
            // Someone else's image is a link to it: fetching it would tell them it was looked at.
            return source.isImage ? .link(source.url, words: source.words.isEmpty ? source.url : source.words) : .to(source.url)
        }
        let name = escaped(title)
        return """
            <!DOCTYPE html>
            <html>
            <head>
            <meta charset="utf-8">
            <meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline'">
            <meta name="viewport" content="width=device-width">
            <title>\(name.isEmpty ? "Note" : name)</title>
            <style>\(style)</style>
            </head>
            <body>
            \(name.isEmpty ? "" : "<h1 class=\"title\">\(name)</h1>\n")\(page.map { "<p><img src=\"\($0)\"></p>\n" } ?? "")\(content)</body>
            </html>

            """
    }

    private nonisolated static func escaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// The note's page as it is on screen, on white.
    private nonisolated static let style = """
        :root { color-scheme: light; }
        body { font: 16px/1.5 ui-serif, "New York", Georgia, serif; color: #1d1d1f; max-width: 42em; margin: 0 auto; padding: 2em 1.5em; overflow-wrap: break-word; -webkit-text-size-adjust: none; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
        h1, h2, h3, h4, h5, h6 { font-weight: 600; line-height: 1.25; margin: 1.2em 0 .4em; break-after: avoid; }
        h1 { font-size: 1.5em; } h2 { font-size: 1.25em; } h3, h4, h5, h6 { font-size: 1.08em; }
        h1.title { font-size: 1.75em; margin: 0 0 .6em; }
        p, ul, ol, blockquote, pre, table { margin: 0 0 .7em; }
        ul, ol { padding-left: 1.5em; } li { margin: .15em 0; } li > p { margin: 0; } li > ul, li > ol { margin: 0; }
        li:has(> input), li:has(> p > input) { list-style: none; }
        input { appearance: none; -webkit-appearance: none; box-sizing: border-box; width: .95em; height: .95em; margin: 0 .4em 0 -1.4em; border: 1.5px solid #aea79b; border-radius: .25em; vertical-align: -.1em; }
        input:checked { border-color: #007aff; background: #007aff url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 16 16'%3E%3Cpath d='M3.5 8.5l3 3 6-7' fill='none' stroke='white' stroke-width='2.2' stroke-linecap='round' stroke-linejoin='round'/%3E%3C/svg%3E") center / 100% no-repeat; }
        a { color: #0060d0; text-decoration: none; }
        blockquote { padding-left: 1em; border-left: 3px solid #d9d5cd; color: #5f5b55; }
        code { font: .86em ui-monospace, Menlo, monospace; background: #0000000d; border-radius: 4px; padding: .1em .3em; }
        pre { background: #0000000d; border-radius: 8px; padding: .8em 1em; white-space: pre-wrap; } pre code { background: none; padding: 0; }
        hr { border: 0; border-top: 1px solid #d9d5cd; margin: 1.4em 0; }
        table { border-collapse: collapse; width: 100%; } tr { break-inside: avoid; }
        th, td { border: 1px solid #d9d5cd; padding: .35em .7em; text-align: left; vertical-align: top; min-width: 2em; }
        th[align=right], td[align=right] { text-align: right; } th[align=center], td[align=center] { text-align: center; }
        th { font-weight: 600; background: #00000008; }
        img { display: block; max-width: 100%; max-height: 90vh; border-radius: 6px; break-inside: avoid; }
        @page { margin: 54px; }
        @media print { body { max-width: none; padding: 0; } img { max-height: 620px; } }
        """

    /// The note as it's written, with links to its images and files that work where they're saved.
    public static func markdown(_ note: Note, files: AttachmentStore?) async -> Markdown {
        var out = Markdown(text: note.body, files: [], missing: 0), taken: Set<String> = [], page = ""
        for id in note.attachments {
            guard let a = files?.attachment(id), let data = try? await files?.data(for: id) else { out.missing += 1; continue }
            let isPage = id == note.page, words = isPage ? pageWords(note) : words(for: id, in: note.body)
            let name = unused(fileName(words, for: a), &taken)
            out.files.append((folder + "/" + name, data))
            let link = folder + "/" + (name.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._"))) ?? name)
            out.text = out.text.replacingOccurrences(of: AttachmentLink.url(id), with: link, options: .caseInsensitive)
            if isPage { page = "![\(words.filter { !"[]\\".contains($0) && !$0.isNewline })](\(link))\n\n" }
        }
        // One that couldn't be had is its words.
        out.text = RecordLink.withoutAddresses(RecordLink.shareable(out.text.replacingOccurrences(of: #"!?\[([^\]\n]*)\]\(bureau://attachment/[^)\s]*\)"#, with: "$1", options: [.regularExpression, .caseInsensitive])))
        out.text = page + out.text
        let title = RecordLink.withoutAddresses(note.title)
        if !title.isEmpty { out.text = "# \(title)\n\n" + out.text }
        return out
    }

    /// What a handwritten note's page is called wherever its image goes.
    public nonisolated static func pageWords(_ note: Note) -> String { RecordLink.withoutAddresses(note.scan?.pageName ?? "") }

    /// What a link calls an attachment.
    nonisolated static func words(for id: UUID, in text: String) -> String {
        guard let link = text.range(of: "](" + AttachmentLink.url(id), options: .caseInsensitive), let open = text[..<link.lowerBound].lastIndex(where: { $0 == "[" || $0.isNewline }), text[open] == "[" else { return "" }
        return String(text[text.index(after: open)..<link.lowerBound])
    }

    nonisolated static func unused(_ name: String, _ taken: inout Set<String>) -> String {
        let n = name as NSString
        var new = name, i = 2
        while !taken.insert(new.lowercased()).inserted { new = n.deletingPathExtension + " \(i)" + (n.pathExtension.isEmpty ? "" : "." + n.pathExtension); i += 1 }
        return new
    }

    /// A name for a file that can't lead anywhere but the folder it's saved in, hide itself, or be too long for a disk.
    public nonisolated static func fileName(_ words: String, or fallback: String = "Note") -> String {
        let unsafe = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines).union(.illegalCharacters)
        // Marks that turn text around can make one kind of file look like another.
        let turning = CharacterSet(charactersIn: "\u{200E}\u{200F}\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}")
        var name = String(String.UnicodeScalarView(words.unicodeScalars.filter { !turning.contains($0) }.map { unsafe.contains($0) ? " " : $0 }))
        name = name.split(separator: " ").joined(separator: " ")
        name = String(name.drop { $0 == "." || $0 == " " })
        while name.utf8.count > 180 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? fallback : name
    }

    /// The name of a note's image or file wherever it's saved, dragged, opened or shared. Its ending is what it is, not what
    /// someone called it.
    public nonisolated static func fileName(_ words: String, for a: Attachment?) -> String {
        let name = fileName(words, or: a?.isImage == true ? "Image" : "File")
        let has = (name as NSString).pathExtension.lowercased()
        // Nobody knows what it is, so it keeps its ending, unless opening one of those would do something.
        guard let a, let type = UTType(mimeType: a.mime), type != .data, let ending = type.preferredFilenameExtension else { return runs(has) ? name + ".data" : name }
        // Not one of a kind of it: a shell script is plain text too.
        return type.tags[.filenameExtension]?.contains(has) == true ? name : name + "." + ending
    }

    private nonisolated static func runs(_ ending: String) -> Bool {
        if ["command", "tool", "terminal", "webloc", "inetloc", "fileloc", "url", "lnk", "workflow", "action", "shortcut", "pkg", "mpkg", "dmg", "iso", "mobileconfig", "svg", "xhtml", "jar", "exe", "msi", "bat", "cmd", "ps1", "vbs"].contains(ending) { return true }
        guard let type = UTType(filenameExtension: ending) else { return false }
        return [.executable, .script, .application, .html, .internetLocation, .diskImage].contains { type.conforms(to: $0) }
    }
}
