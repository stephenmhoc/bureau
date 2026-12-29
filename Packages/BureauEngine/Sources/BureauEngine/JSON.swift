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
    static let placementKeys: Set<String> = ["area", "project", "folder", "heading", "owner", "from", "to", "kind"]

    /// More than an attachment of a note in the deepest folder takes.
    static let maxDepth = Schema.maxFolderDepth * 2

    /// - Parameter lookup: the current fields of another record, to follow headings, projects and owners. nil for one
    ///   that's missing or was purged, which says nothing about where it was.
    static func placements(of ref: RecordRef, fields: Fields, lookup: (RecordRef) -> Fields?, depth: Int = 0) -> [Scope.Placement] {
        guard depth < maxDepth else { return [.unknown] }   // a cycle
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
            if fields["heading"]?.string != nil { places += follow(.heading, uuid(fields, "heading")) }
            // A folder has no scope of its own: it's as private as where it is.
            if [.note, .folder].contains(ref.type), fields[Schema.folder]?.string != nil { places += follow(.folder, uuid(fields, Schema.folder)) }
            if let area = uuid(fields, "area") { places.append(.init(area: area)) }
            return places.isEmpty ? [.init()] : places
        }

        func follow(_ type: RecordType, _ id: UUID?) -> [Scope.Placement] {
            guard let id, let list = lookup(RecordRef(type, id)) else { return [.unknown] }
            return placements(of: RecordRef(type, id), fields: list, lookup: lookup, depth: depth + 1)
        }
    }

    /// The area or project that something filed in a folder is in through it, as the fields that would file it there itself.
    /// Everything else is where it says.
    static func home(of fields: Fields, lookup: (RecordRef) -> Fields?) -> Fields {
        var at = fields, left = Schema.maxFolderDepth
        while let id = at[Schema.folder]?.string.flatMap(UUID.init(uuidString:)), left > 0, let folder = lookup(RecordRef(.folder, id)) { (at, left) = (folder, left - 1) }
        return at.filter { ["area", "project"].contains($0.key) }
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
