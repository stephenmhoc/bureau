import BureauCore
import BureauKit
import Foundation

/// A note or journal entry in `--json` output. Every key is always present; missing values are `null`.
public struct NoteJSON: Codable, Equatable, Sendable {
    public var id: String
    public var shortId: String
    public var title: String
    /// note, handwritten, journal or nightly_note.
    public var kind: String
    public var project: RefJSON?
    public var area: RefJSON?
    /// The folder it's in, which may be in others.
    public var folder: RefJSON?
    public var tags: [String]
    public var pinned: Bool
    public var createdBy: String
    public var updatedBy: String
    public var createdAt: String
    public var editedAt: String
    /// The first words of its text.
    public var preview: String
    /// The whole text, Markdown. null in a list.
    public var body: String?
    /// Where a handwritten page is from. null for any other note.
    public var scan: ScanJSON?

    public init(_ n: Note, in s: LibrarySnapshot, body: Bool) {
        id = ShortID.full(n.id)
        shortId = ShortID.of(n.id)
        title = n.displayTitle
        kind = n.kind.rawValue
        project = s.project(s.projectID(of: n)).map { RefJSON(id: ShortID.full($0.id), title: $0.title) }
        area = s.area(s.areaID(of: n)).map { RefJSON(id: ShortID.full($0.id), title: $0.title) }
        folder = s.folder(n.folder).map { RefJSON(id: ShortID.full($0.id), title: $0.title) }
        tags = n.tags
        pinned = n.pinned
        createdBy = n.createdBy.description
        updatedBy = n.updatedBy.description
        createdAt = ISO8601DateFormatter().string(from: n.createdAt)
        editedAt = ISO8601DateFormatter().string(from: n.editedAt)
        preview = String(n.preview.prefix(200))
        self.body = body ? n.body : nil
        scan = n.scan.map(ScanJSON.init)
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(shortId, forKey: .shortId)
        try c.encode(title, forKey: .title)
        try c.encode(kind, forKey: .kind)
        try c.encode(project, forKey: .project)
        try c.encode(area, forKey: .area)
        try c.encode(folder, forKey: .folder)
        try c.encode(tags, forKey: .tags)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(createdBy, forKey: .createdBy)
        try c.encode(updatedBy, forKey: .updatedBy)
        try c.encode(createdAt, forKey: .createdAt)
        try c.encode(editedAt, forKey: .editedAt)
        try c.encode(preview, forKey: .preview)
        try c.encode(body, forKey: .body)
        try c.encode(scan, forKey: .scan)
    }
}

/// The notebook and page a handwritten note is.
public struct ScanJSON: Codable, Equatable, Sendable {
    public var from: String
    public var document: String
    /// The folders the notebook is in, outermost first.
    public var folder: [String]
    public var page: Int
    public var pages: Int
    public var written: String?
    /// Who read the handwriting. null while nobody has.
    public var reader: String?

    init(_ s: Scan) { (from, document, folder, page, pages, written, reader) = (s.from, s.document, s.folder, s.page, s.pages, s.written, s.reader) }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(from, forKey: .from)
        try c.encode(document, forKey: .document)
        try c.encode(folder, forKey: .folder)
        try c.encode(page, forKey: .page)
        try c.encode(pages, forKey: .pages)
        try c.encode(written, forKey: .written)
        try c.encode(reader, forKey: .reader)
    }
}

public extension Printer {
    func json(_ n: Note, body: Bool = false) -> NoteJSON { NoteJSON(n, in: snapshot, body: body) }

    /// `2e3f4a5b  Title  (Yesterday · Garden · from claude-code)`
    func line(_ n: Note) -> String {
        var details = [day(n.kind == .journal ? n.createdAt : n.editedAt)]
        if let home = snapshot.homeTitle(of: n) { details.append(home) }
        if let s = n.scan { details.append("\(s.from): \(s.document), page \(s.page) of \(s.pages)") }
        details += n.tags.map { "@" + $0 }
        if let agent = n.agentName { details.append("from " + agent) }
        return "\(ShortID.of(n.id))  \(n.displayTitle)  (\(details.joined(separator: " · ")))"
    }

    private func day(_ date: Date) -> String {
        let d = Day(date, calendar: calendar)
        return switch d.days(until: today, calendar: calendar) {
        case ...0: "today"
        case 1: "yesterday"
        default: d.description
        }
    }
}

public extension Resolve {
    enum NoteMatch: Equatable {
        case one(Note)
        case many([Note])
        case none
    }

    /// The note `words` name: by id or short id, by its whole title, or else by a search only it matches.
    static func note(_ words: [String], in s: LibrarySnapshot, kinds: Set<NoteKind> = [.note, .handwritten], search: (String) -> [Note]) -> NoteMatch {
        func pick(_ found: [Note]) -> NoteMatch { found.isEmpty ? .none : found.count == 1 ? .one(found[0]) : .many(found) }
        let all = s.notes.filter { kinds.contains($0.kind) }
        if words.count == 1, let hex = ShortID.hex(words[0]) {
            let byID = all.filter { ShortID.matches($0.id, hex) }
            if !byID.isEmpty { return pick(byID) }
        }
        let query = words.joined(separator: " ")
        let named = all.filter { $0.displayTitle.lowercased() == query.lowercased() }
        return named.isEmpty ? pick(search(query).filter { kinds.contains($0.kind) }) : pick(named)
    }
}
