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

    /// - Parameter lookup: the current fields of another record, to follow headings, projects and owners. nil for one
    ///   that's missing or was purged, which says nothing about where it was.
    static func placements(of ref: RecordRef, fields: Fields, lookup: (RecordRef) -> Fields?, depth: Int = 0) -> [Scope.Placement] {
        guard depth < 4 else { return [.unknown] }   // a cycle
        func uuid(_ f: Fields, _ key: String) -> UUID? { f[key]?.string.flatMap(UUID.init(uuidString:)) }
        func follow(_ key: String) -> [Scope.Placement] {
            guard let target = fields[key]?.string.flatMap(Schema.parseRef), let parent = lookup(target) else { return [.unknown] }
            return placements(of: target, fields: parent, lookup: lookup, depth: depth + 1)
        }
        /// A project that's gone still has its id, which only a scope naming that project matches.
        func inProject(_ id: UUID) -> Scope.Placement {
            .init(area: uuid(lookup(RecordRef(.project, id)) ?? [:], "area"), project: id)
        }

        switch ref.type {
        case .area:
            return [.init(area: ref.id)]
        case .project:
            return [.init(area: uuid(fields, "area"), project: ref.id)]
        case .heading:
            return [uuid(fields, "project").map(inProject) ?? .unknown]
        case .note where [NoteKind.journal.rawValue, NoteKind.nightlyNote.rawValue].contains(fields["kind"]?.string ?? ""):
            return [.init(isJournal: true)]
        case .attachment:
            return follow("owner")
        case .link:
            return follow("from") + follow("to")
        default:
            // Normally one of these at most, but nothing stops a record from having several: every one must be in scope.
            var places = uuid(fields, "project").map { [inProject($0)] } ?? []
            if fields["heading"]?.string != nil { places += follow(heading: uuid(fields, "heading")) }
            if let area = uuid(fields, "area") { places.append(.init(area: area)) }
            return places.isEmpty ? [.init()] : places
        }

        func follow(heading id: UUID?) -> [Scope.Placement] {
            guard let id, let heading = lookup(RecordRef(.heading, id)) else { return [.unknown] }
            return placements(of: RecordRef(.heading, id), fields: heading, lookup: lookup, depth: depth + 1)
        }
    }

    /// Whether every scope that has something at `there` also has what's at `here`, so whoever sees the one could see the other.
    static func reveals(_ there: [Scope.Placement], nothingBeyond here: [Scope.Placement]) -> Bool {
        here.allSatisfy { h in
            there.contains { t in
                // A whole area takes in its projects. The other way round, a project can be had without its area.
                t == h || t.isUnknown || (!t.isJournal && !h.isJournal && !h.isUnknown && t.project == nil && t.area != nil && t.area == h.area)
            }
        }
    }

    /// Records only a device with access to everything may see or write: they configure the whole library.
    /// Agents never see them.
    static let wholeLibraryTypes: Set<RecordType> = [.agent, .device, .settings, .session]
}
