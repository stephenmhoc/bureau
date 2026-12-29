import BureauCore
import BureauEngine
import Foundation
import GRDB

/// Text and links that come from outside Bureau: another app, a web page, Siri. They're only ever text, and links to a
/// page, a message or a call.
public enum Outside {
    public static let longestTitle = 500
    /// Far more than anyone selects on purpose, and little enough to sync.
    public static let longestText = 200_000

    /// Text as typed: no control characters, nor the marks that make text read in another order than it's stored, nor any that
    /// can't be seen but for those that belong to an emoji or a letter.
    public static func clean(_ text: String, limit: Int, lines: Bool) -> String {
        // What's left of the flag of a place such as Wales, which is spelled in such marks.
        var out = String.UnicodeScalarView(), last: Unicode.Scalar?, flag = 0
        // Enough for as many characters, and no more of something huge.
        for c in text.unicodeScalars.prefix(limit * 8) {
            defer { flag = c == "\u{1F3F4}" ? 6 : ("\u{E0020}"..."\u{E007E}").contains(c) ? max(0, flag - 1) : 0 }
            switch c {
            // Old line endings, and the ones a browser's selection has.
            case "\r", "\u{2028}", "\u{2029}": out.append(lines ? "\n" : " ")
            case "\n": if last != "\r" { out.append(lines ? c : " ") }
            case "\t": out.append(lines ? c : " ")
            case "\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}": break
            case "\u{200B}", "\u{2060}"..."\u{2064}", "\u{FEFF}", "\u{180E}": break
            case "\u{E0000}"..."\u{E007F}": if flag > 0 { out.append(c) }
            // They join or change the one before, once.
            case "\u{200C}", "\u{200D}": if let before = out.last, !isJoiner(before) { out.append(c) }
            case "\u{FE00}"..."\u{FE0F}", "\u{E0100}"..."\u{E01EF}": if let before = out.last, !isJoiner(before), !before.properties.isVariationSelector { out.append(c) }
            default: if c.properties.generalCategory != .control { out.append(c) }
            }
            last = c
        }
        return String(String(out).prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isJoiner(_ c: Unicode.Scalar) -> Bool { c == "\u{200C}" || c == "\u{200D}" }

    /// Nil for any that isn't to a page, a message or a call, as in `RichText.safe`: another app's could run or change something.
    public static func link(_ url: URL?) -> URL? {
        guard let url, let scheme = url.scheme?.lowercased() else { return nil }
        return ["mailto", "tel"].contains(scheme) || ["http", "https"].contains(scheme) && url.host()?.isEmpty == false ? url : nil
    }

    /// Another app's link, as words, so that sharing it isn't sharing nothing. Not one that's no use to read, or holds a key.
    static func words(_ url: URL?) -> String {
        guard let url, link(url) == nil, let scheme = url.scheme?.lowercased(), !["file", "javascript", "data", "blob", "about"].contains(scheme), !scheme.hasPrefix("bureau") else { return "" }
        return clean(url.absoluteString, limit: 3000, lines: false)
    }

    /// What was shared as text, with that at the end.
    public static func text(_ text: String?, _ url: URL?) -> String? {
        let words = words(url)
        return words.isEmpty || clean(text ?? "", limit: 3000, lines: false) == words ? text : [text ?? "", words].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

/// What another app handed over, on its way into a note: a page's link with what was selected on it, or text.
public struct NoteCapture: Equatable, Sendable {
    public var title: String
    public var text: String
    public let link: URL?
    /// The page's own name.
    public let linkTitle: String
    /// What was selected on the page.
    public let quote: String
    /// Text on its own, as it came, before its first line became the title.
    public let whole: String

    /// - Parameters:
    ///   - title: the page's title, when the app gave one.
    ///   - text: the text shared, or selected on the page.
    public init(title: String? = nil, url: URL? = nil, text: String? = nil) {
        let name = Outside.clean(title ?? "", limit: Outside.longestTitle, lines: false)
        var text = Outside.clean(Outside.text(text, url) ?? "", limit: Outside.longestText, lines: true)
        var link = Outside.link(url)
        // Many apps share a link as text.
        if link == nil, !text.contains(where: \.isWhitespace), let only = URL(string: text), ["http", "https"].contains(only.scheme?.lowercased()), only.host() != nil {
            (link, text) = (only, "")
        }
        self.link = link
        whole = link == nil ? text : ""
        if let link {
            linkTitle = name.isEmpty ? Self.short(link) : name
            // Some share the link again, or the title, as text.
            quote = text == link.absoluteString || text == name ? "" : text
            (self.title, self.text) = (linkTitle, "")
            return
        }
        (linkTitle, quote) = ("", "")
        guard name.isEmpty || text == name else { (self.title, self.text) = (name, text); return }
        // As in Apple Notes, the first line names the note, unless it's a whole paragraph.
        let lines = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: true), first = lines.first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
        if first.count <= 120 {
            (self.title, self.text) = (first, lines.count > 1 ? String(lines[1]).trimmingCharacters(in: .whitespacesAndNewlines) : "")
        } else {
            (self.title, self.text) = ("", text)
        }
    }

    /// Text for the end of a note, which has a title already.
    public init(adding text: String) {
        self.init(text: text)
        if link == nil { (title, self.text) = ("", whole) }
    }

    public var isEmpty: Bool { (title + text + quote).allSatisfy(\.isWhitespace) && link == nil }

    /// What goes in the note, as Markdown.
    /// - Parameters:
    ///   - isNew: under a title of its own, which needn't be said again, rather than at the end of another note.
    ///   - files: the Markdown of the images and files that go with it.
    public func markdown(isNew: Bool, files: [String] = []) -> String {
        var parts = [text.trimmingCharacters(in: .whitespacesAndNewlines)]
        if !isNew, link == nil, !title.isEmpty { parts.insert(title, at: 0) }
        if let link {
            let words = isNew && title == linkTitle ? Self.short(link) : linkTitle
            // A bracket would end the link early.
            let address = link.absoluteString.replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
            parts.append("[\(words.filter { !"[]\\".contains($0) })](\(address))")
        }
        if !quote.isEmpty { parts.append(quote.split(separator: "\n", omittingEmptySubsequences: false).map { $0.isEmpty ? ">" : "> \($0)" }.joined(separator: "\n")) }
        return (parts + files).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// "example.com/venues"
    public static func short(_ url: URL) -> String {
        guard let host = url.host() else { return url.absoluteString }
        let name = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host, path = url.path(percentEncoded: false)
        let whole = path == "/" ? name : name + (path.hasSuffix("/") ? String(path.dropLast()) : path)
        return whole.count > 50 ? name : whole
    }
}

/// A note in a list to choose from, with as little of it as its row shows: an extension hasn't the memory for every note's text.
public struct NoteSummary: Identifiable, Hashable, Sendable {
    public let id: UUID
    public let title: String
    public let place: NotePlace
    public let editedAt: Date

    /// Notes text can be added to: the ones edited last, or those with every word of `query`, best first.
    public static func notes(in store: ReplicaStore, matching query: String = "", limit: Int = 30) throws -> [NoteSummary] {
        // Some of what's found is the journal's.
        let found = query.allSatisfy(\.isWhitespace) ? nil : try store.search(query, types: [.note], limit: limit * 4).map(\.id.uuidString)
        if found?.isEmpty == true { return [] }
        let rows = try store.db.read { db in
            try Row.fetchAll(db, sql: """
                SELECT id, json_extract(state, '$.fields.title') AS title, substr(json_extract(state, '$.fields.body'), 1, 2000) AS body,
                    json_extract(state, '$.fields.area') AS area, json_extract(state, '$.fields.project') AS project, json_extract(state, '$.fields.folder') AS folder,
                    MAX(COALESCE(json_extract(state, '$.clocks.title'), ''), COALESCE(json_extract(state, '$.clocks.body'), '')) AS edited
                FROM view WHERE type = 'note' AND deleted = 0 AND COALESCE(json_extract(state, '$.fields.kind'), 'note') IN ('note', 'handwritten')
                \(found.map { "AND id IN (\($0.map { _ in "?" }.joined(separator: ", ")))" } ?? "")
                ORDER BY edited DESC LIMIT ?
                """, arguments: StatementArguments(found ?? []) + [limit])
        }
        let notes: [NoteSummary] = rows.compactMap { row in
            guard let id = UUID(uuidString: row["id"]) else { return nil }
            let title = (row["title"] as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines), edited = HLC(row["edited"] as String? ?? "").flatMap { $0.millis > 0 ? $0 : nil }
            func ref(_ key: String) -> UUID? { (row[key] as String?).flatMap(UUID.init(uuidString:)) }
            return NoteSummary(id: id, title: title.isEmpty ? Note.plainText(row["body"] as String? ?? "") ?? "New Note" : title,
                               place: NotePlace(area: ref("area"), project: ref("project"), folder: ref("folder")),
                               editedAt: edited.map { Date(timeIntervalSince1970: Double($0.millis) / 1000) } ?? id.madeAt ?? .distantPast)
        }
        guard let found else { return notes }
        let places = Dictionary(uniqueKeysWithValues: zip(found, found.indices))
        return notes.sorted { places[$0.id.uuidString] ?? 0 < places[$1.id.uuidString] ?? 0 }
    }
}

public extension Library {
    /// Adds text at the end of a note, from outside its editor: Siri, or the share sheet. An editor that has it open takes it in like
    /// any other change from elsewhere. Works on notes this library doesn't show, as in an extension.
    /// - Returns: false when the note isn't there to be written in, or it couldn't be saved.
    func append(_ text: String, toNote id: UUID) -> Bool {
        let ref = RecordRef(.note, id)
        func added(to body: String) -> String {
            guard !body.allSatisfy(\.isWhitespace) else { return text }
            return body + (body.hasSuffix("\n\n") ? "" : body.hasSuffix("\n") ? "\n" : "\n\n") + text
        }
        guard let s = try? store.record(ref), !s.deleted, s.fields["kind"]?.string != NoteKind.journal.rawValue else { return false }
        if let open = noteSessions.allObjects.first(where: { $0.id == id }) {
            // What's being typed goes in first.
            open.save()
            open.edit(text: added(to: open.text))
            open.save()
            return !open.hasUnsavedChanges
        }
        let body = s.fields[Schema.body]?.string ?? ""
        return run { try store.editNote(ref, body: added(to: body), seen: body) }
    }
}
