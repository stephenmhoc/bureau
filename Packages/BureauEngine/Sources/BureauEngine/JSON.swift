import BureauCore
import Foundation

/// JSON columns. Keys are sorted so the same value always encodes to the same text.
enum JSON {
    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return e
    }()

    static func encode(_ value: some Encodable) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }

    static func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }
}

/// Where a record is filed, for scope checks. A record can sit in more than one place (a link joins two records),
/// and a caller must be able to see every one of them.
enum Placing {
    /// Fields that decide placement. A change to one of these can move other records in or out of scope too.
    static let placementKeys: Set<String> = ["area", "project", "heading", "owner", "from", "to", "kind"]

    /// - Parameter lookup: the current fields of another record, to follow headings, projects and owners.
    static func placements(of ref: RecordRef, fields: Fields, lookup: (RecordRef) -> Fields?, depth: Int = 0) -> [Scope.Placement] {
        guard depth < 4 else { return [.init(isJournal: true)] }   // a cycle: treat as hidden from scoped callers
        func uuid(_ f: Fields, _ key: String) -> UUID? { f[key]?.string.flatMap(UUID.init(uuidString:)) }
        func follow(_ key: String) -> [Scope.Placement] {
            guard let target = fields[key]?.string.flatMap(Schema.parseRef) else { return [.init(isJournal: true)] }
            return placements(of: target, fields: lookup(target) ?? [:], lookup: lookup, depth: depth + 1)
        }

        switch ref.type {
        case .area:
            return [.init(area: ref.id)]
        case .project:
            return [.init(area: uuid(fields, "area"), project: ref.id)]
        case .heading:
            let project = uuid(fields, "project")
            return [.init(area: project.flatMap { uuid(lookup(RecordRef(.project, $0)) ?? [:], "area") }, project: project)]
        case .note where [NoteKind.journal.rawValue, NoteKind.nightlyNote.rawValue].contains(fields["kind"]?.string ?? ""):
            return [.init(isJournal: true)]
        case .attachment:
            return follow("owner")
        case .link:
            return follow("from") + follow("to")
        default:
            let heading = uuid(fields, "heading")
            let project = uuid(fields, "project") ?? heading.flatMap { uuid(lookup(RecordRef(.heading, $0)) ?? [:], "project") }
            let area = uuid(fields, "area") ?? project.flatMap { uuid(lookup(RecordRef(.project, $0)) ?? [:], "area") }
            return [.init(area: area, project: project)]
        }
    }

    /// Records only a device with access to everything may see or write: they configure the whole library.
    /// Agents never see them.
    static let wholeLibraryTypes: Set<RecordType> = [.agent, .device, .settings, .session]
}
