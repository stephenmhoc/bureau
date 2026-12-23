import BureauCore
import BureauKit
import Foundation
import GhostKit

/// One line under "Before you publish".
public struct PublishCheck: Identifiable, Equatable, Sendable {
    public enum Result: Sendable { case passed, warning, blocked, working }
    /// What the sheet offers beside it.
    public enum Remedy: Sendable { case showHistory, tryAgain, allow }

    public var id: String
    public var title: String
    /// At the end of the line: "2 of 2".
    public var note: String?
    /// What's wrong and what to do about it.
    public var detail: String?
    public var result: Result
    public var remedy: Remedy?
}

public enum PublishChecks {
    /// How far a note's own image has got on its way into the post.
    public enum ImageState: Sendable, Equatable { case ready, loading, failed(String) }

    /// About the text itself. `review` and `images` change while the sheet is open.
    /// - Parameter kind: what each attachment in the text is.
    public static func run(title: String, body: String, kind: (UUID) -> PublishAttachment) -> [PublishCheck] {
        var out: [PublishCheck] = []
        let outline = MarkdownOutline(body)
        let sent = RecordLink.publishable(body), name = RecordLink.withoutAddresses(title)
        if name.allSatisfy(\.isWhitespace), sent.allSatisfy(\.isWhitespace) {
            out.append(PublishCheck(id: "empty", title: "There’s nothing to publish yet", result: .blocked))
        }
        if RecordLink.hasSetupLink(title) || RecordLink.hasSetupLink(body) {
            out.append(PublishCheck(id: "key", title: "There’s a setup link in it", detail: "It holds a key to your Bureau. Take it out of the note to publish the rest.", result: .blocked))
        }
        if PublishText.titleLeadsToBureau(title) || PublishText.hasAddress(name) {
            out.append(PublishCheck(id: "title", title: "The title opens your Bureau", detail: "Nobody else can go there. Take the address out of the title to publish the rest.", result: .blocked))
        }
        out += tables(body, outline)
        out += links(outline)
        out += attachments(body, outline, kind)
        guard !out.contains(where: { $0.result == .blocked }) else { return out }
        if PublishText.hasAddress(PublishText.withoutOwnImages(sent)) {
            // Written so that it's one only on the page.
            out.append(PublishCheck(id: "bureau", title: "There’s an address in your Bureau in it", detail: "Nobody else can go there. Take it out to publish the rest.", result: .blocked))
        } else if sent != body || name != title {
            out.append(PublishCheck(id: "addresses", title: "Addresses in your Bureau stay behind", detail: "Nobody else can go there, so they’re left out of the post.", result: .warning))
        }
        return out
    }

    /// Agents' edits I haven't kept or undone, and changes made in two places.
    public static func review(unreviewed: Int, conflicts: Int) -> [PublishCheck] {
        var out: [PublishCheck] = []
        if unreviewed > 0 {
            out.append(PublishCheck(id: "edits", title: "\(unreviewed) edit\(unreviewed == 1 ? "" : "s") by an agent to review", result: .warning, remedy: .showHistory))
        }
        if conflicts > 0 {
            out.append(PublishCheck(id: "conflicts", title: "Changed in two places", detail: "Choose which version to keep first, or this one goes out.", result: .warning,
                                    remedy: out.isEmpty ? .showHistory : nil))
        }
        return out
    }

    /// The HTML in a text, which goes to the site as it is: scripts and the like only once I've allowed them.
    public struct HTML: Sendable {
        let active: String?
        private let first: String?

        public init(_ body: String, title: String = "") {
            active = PublishText.activeHTML(in: body) ?? PublishText.activeHTML(inTitle: title)
            let all = MarkdownOutline(body).html
            first = (all.first { !$0.hasPrefix("<!--") } ?? all.first)?.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first
                .map { $0.count > 40 ? $0.prefix(40) + "…" : String($0) }
        }

        /// - Parameters:
        ///   - agent: who changed the text, if an agent did.
        ///   - raw: what Micro.blog could make of it, when it goes there. That's allowed apart, once what the note itself has is.
        func checks(isAllowed: Bool, agent: String?, raw: PublishText.Raw? = nil, isRawAllowed: Bool = false) -> [PublishCheck] {
            let who = agent.map { " \($0) changed this text." } ?? ""
            if let active, !isAllowed || raw?.active == nil || isRawAllowed {
                if isAllowed { return [PublishCheck(id: "html", title: "Code in it can run", detail: "You allowed “\(active)” in this text." + who, result: .warning)] }
                return [PublishCheck(id: "html", title: "Code in it can run", detail: "“\(active)” can do things on your site, or to people who read it." + who, result: .blocked, remedy: .allow)]
            }
            if let active = raw?.active {
                if isRawAllowed { return [PublishCheck(id: "html", title: "Code in it may run on Micro.blog", detail: "You allowed “\(active)” in this text." + who, result: .warning)] }
                return [PublishCheck(id: "html", title: "Code in it may run on Micro.blog", detail: "Micro.blog makes the page itself, so “\(active)” may not stay words there, even in a code sample." + who, result: .blocked, remedy: .allow)]
            }
            return first.map { [PublishCheck(id: "html", title: "There’s HTML in it", detail: "“\($0)” goes out as it is, not as words." + who, result: .warning)] } ?? []
        }
    }

    /// In the tags, the address or the excerpt.
    static let fields = PublishCheck(id: "fields", title: "What you typed has an address in your Bureau", detail: "Nobody else can go there. Take it out of the tags, address or excerpt.", result: .blocked)

    /// Something Micro.blog could make a link into Bureau of.
    static let rawBureau = PublishCheck(id: "bureau", title: "Something in it may open your Bureau", detail: "Micro.blog makes the page itself, so even a code sample with a link to Bureau can become one there. Take it out to publish the rest.", result: .blocked)

    /// - Parameter states: the note's images that the chosen sites need.
    public static func images(_ states: [ImageState]) -> [PublishCheck] {
        guard !states.isEmpty else { return [] }
        let one = states.count == 1
        for case .failed(let why) in states {
            return [PublishCheck(id: "images", title: one ? "The image can’t go with it yet" : "An image can’t go with it yet", detail: why, result: .blocked, remedy: .tryAgain)]
        }
        if states.contains(.loading) { return [PublishCheck(id: "images", title: one ? "Getting the image…" : "Getting the images…", result: .working)] }
        return [PublishCheck(id: "images", title: one ? "The image goes with it" : "The images go with it", result: .passed)]
    }

    // MARK: Tables

    private static func tables(_ body: String, _ outline: MarkdownOutline) -> [PublishCheck] {
        let blocks = tableBlocks(body)
        guard outline.tables > 0 || !blocks.isEmpty else { return [] }
        var problem: String?
        for rows in blocks where problem == nil {
            let head = cells(rows[0]), first = head.first { !$0.isEmpty } ?? "", name = first.isEmpty ? "One table" : "The table starting “\(first)”"
            if rows.count < 2 || !isDivider(rows[1]) {
                problem = "\(name) has no line of dashes under its first row, so it would show as plain text."
            } else if cells(rows[1]).count != head.count {
                problem = "\(name) has \(head.count) column\(head.count == 1 ? "" : "s") in its first row and \(cells(rows[1]).count) in the line under it, so it would show as plain text."
            } else if let long = rows.dropFirst(2).firstIndex(where: { cells($0).count > head.count }) {
                problem = "\(name) has a row with more cells than columns (row \(long - 1)). The extra ones would be left out."
            }
        }
        let many = max(outline.tables, blocks.count) > 1
        if let problem { return [PublishCheck(id: "tables", title: many ? "A table won’t convert cleanly" : "The table won’t convert cleanly", detail: problem, result: .warning)] }
        return [PublishCheck(id: "tables", title: many ? "The tables convert cleanly" : "The table converts cleanly", result: .passed)]
    }

    /// Runs of lines written as tables, whether or not they'd be read as ones: lines that start with a bar.
    private static func tableBlocks(_ body: String) -> [[String]] {
        var out: [[String]] = [], run: [String] = [], fence: Character?
        // An empty line after the last, to end a table there.
        for line in (body + "\n").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { if fence == nil { fence = t.first } else if fence == t.first { fence = nil } }
            if fence == nil, t.hasPrefix("|"), !line.hasPrefix("    ") { run.append(t) } else if !run.isEmpty { out.append(run); run = [] }
        }
        // A lone bar at the start of a line is more likely just that.
        return out.filter { $0.count > 1 || $0[0].filter { $0 == "|" }.count > 2 }
    }

    private static func cells(_ row: String) -> [String] {
        var out = [""], escaped = false
        for c in row {
            if c == "|", !escaped { out.append("") } else { out[out.count - 1].append(c) }
            escaped = c == "\\" && !escaped
        }
        if out.first?.allSatisfy(\.isWhitespace) == true { out.removeFirst() }
        if out.last?.allSatisfy(\.isWhitespace) == true { out.removeLast() }
        return out.map { $0.trimmingCharacters(in: .whitespaces) }
    }

    private static func isDivider(_ row: String) -> Bool {
        let c = cells(row)
        return !c.isEmpty && c.allSatisfy { $0.wholeMatch(of: /:?-+:?/) != nil }
    }

    // MARK: Links

    private static func links(_ outline: MarkdownOutline) -> [PublishCheck] {
        guard !outline.links.isEmpty || !outline.brokenLinks.isEmpty else { return [] }
        func fails(_ why: String) -> [PublishCheck] { [PublishCheck(id: "links", title: "A link needs a look", detail: why, result: .warning)] }
        // First what stops it, or a smaller thing before it would be all that's said. An attachment has a line of its own.
        if let link = outline.links.first(where: { URLComponents(string: $0.url)?.scheme?.lowercased() == "bureau" && PublishText.attachments(in: $0.url).isEmpty }) {
            return [PublishCheck(id: "links", title: "A link opens your Bureau", detail: "Nobody else can follow “\(link.text.isEmpty ? link.url : link.text)”. Take the link out to publish the rest.", result: .blocked)]
        }
        if let text = outline.brokenLinks.first { return fails("“\(text)” isn’t a finished link, so its brackets would show.") }
        for link in outline.links {
            let name = link.text.isEmpty ? link.url : link.text, scheme = URLComponents(string: link.url)?.scheme?.lowercased()
            if link.url.trimmingCharacters(in: .whitespaces).isEmpty { return fails("“\(name)” doesn’t go anywhere.") }
            if scheme == "bureau" { continue }
            // Within the page or the site.
            if link.url.hasPrefix("#") || link.url.hasPrefix("/") { continue }
            guard let scheme else { return fails("“\(name)” goes to “\(link.url)”, which isn’t a whole address. Should it start with https://?") }
            switch scheme {
            case "http", "https":
                guard let host = URLComponents(string: link.url)?.host, !host.isEmpty else { return fails("“\(name)” goes to “\(link.url)”, which isn’t an address.") }
            case "mailto", "tel": break
            default: return fails("“\(name)” goes to a “\(scheme)” address, which a browser may not open.")
            }
        }
        return [PublishCheck(id: "links", title: outline.links.count == 1 ? "The link is complete" : "The links are complete", result: .passed)]
    }

    // MARK: Images and files

    private static func attachments(_ body: String, _ outline: MarkdownOutline, _ kind: (UUID) -> PublishAttachment) -> [PublishCheck] {
        var out: [PublishCheck] = []
        let own = PublishText.attachments(in: body)
        if let file = own.first(where: { kind($0) == .file }) {
            let name = outline.links.first { $0.url.lowercased() == AttachmentLink.url(file) }?.text ?? ""
            out.append(PublishCheck(id: "files", title: "Files can’t be published", detail: "Take out \(name.isEmpty ? "the file" : "“\(name)”") to publish the rest.", result: .blocked))
        }
        func scheme(_ url: String) -> String { URLComponents(string: url)?.scheme?.lowercased() ?? "" }
        if own.contains(where: { kind($0) == .missing }) || outline.images.contains(where: { scheme($0.url) == "bureau" && PublishText.attachments(in: $0.url).isEmpty }) {
            out.append(PublishCheck(id: "missing", title: "An image isn’t there any more", detail: "Take it out or add it again to publish the rest.", result: .blocked))
        }
        if outline.images.contains(where: { !["http", "https", "bureau"].contains(scheme($0.url)) }) {
            out.append(PublishCheck(id: "strays", title: "An image won’t show", detail: "It isn’t in this note or on the web.", result: .warning))
        }
        // Written as HTML, say, where the outline doesn't look.
        if !out.contains(where: { $0.result == .blocked }), !outline.links.contains(where: { scheme($0.url) == "bureau" && PublishText.attachments(in: $0.url).isEmpty }), PublishText.leadsToBureau(PublishText.withoutOwnImages(body)) {
            out.append(PublishCheck(id: "bureau", title: "Something in it opens your Bureau", detail: "Nobody else can go there. Take it out to publish the rest.", result: .blocked))
        }
        return out
    }
}
