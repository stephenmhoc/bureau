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

/// Where a record is filed, for scope checks.
enum Placing {
    /// `projectArea` looks up which area a project is in, so a to-do in a project counts as being in that area.
    static func placement(of ref: RecordRef, fields: Fields, projectArea: (UUID) -> UUID?) -> Scope.Placement {
        func uuid(_ key: String) -> UUID? { fields[key]?.string.flatMap(UUID.init(uuidString:)) }
        switch ref.type {
        case .area:
            return .init(area: ref.id)
        case .project:
            return .init(area: uuid("area"), project: ref.id)
        case .note where [NoteKind.journal.rawValue, NoteKind.nightlyNote.rawValue].contains(fields["kind"]?.string ?? ""):
            return .init(isJournal: true)
        default:
            let project = uuid("project")
            return .init(area: uuid("area") ?? project.flatMap(projectArea), project: project)
        }
    }

    /// Records only a device with access to everything may write: they configure the whole library.
    static let wholeLibraryTypes: Set<RecordType> = [.agent, .device, .settings, .session]
}
