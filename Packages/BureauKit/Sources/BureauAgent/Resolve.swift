import BureauKit
import Foundation

/// Short ids: the last 8 hex digits of a UUID. Ids are UUIDv7, whose leading digits are a millisecond timestamp
/// shared by everything made within about a minute, so the random tail is what tells them apart. The whole UUID, or
/// any tail of 4 or more of its hex digits (dashes ignored), is accepted anywhere an id is. A tail shorter than 8 that
/// could be a word or a number, such as `feed` or `2027`, needs a `#` in front.
public enum ShortID {
    public static let length = 8

    public static func of(_ id: UUID) -> String { String(id.uuidString.lowercased().suffix(length)) }

    /// The id as printed in full: lowercase.
    public static func full(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// The hex digits of `text` if it can be an id or a short id, else nil.
    public static func hex(_ text: String) -> String? {
        let marked = text.hasPrefix("#")
        let t = text.lowercased().dropFirst(marked ? 1 : 0)
        guard t.allSatisfy({ $0.isHexDigit || $0 == "-" }) else { return nil }
        let hex = t.filter(\.isHexDigit)
        guard hex.count >= 4, hex.count <= 32 else { return nil }
        if !marked, hex.count < length, hex.allSatisfy(\.isLetter) || hex.allSatisfy(\.isNumber) { return nil }
        return hex
    }

    /// Whether `hex` is the whole id or a tail of it.
    public static func matches(_ id: UUID, _ hex: String) -> Bool {
        id.uuidString.lowercased().filter(\.isHexDigit).hasSuffix(hex)
    }
}

/// What a list argument names.
public enum ListTarget: Equatable, Sendable {
    case builtin(ListID)
    case project(Project)
    case area(Area)
    case folder(Folder)

    public var listID: ListID {
        switch self {
        case .builtin(let id): id
        case .project(let p): .project(p.id)
        case .area(let a): .area(a.id)
        case .folder(let f): .folder(f.id)
        }
    }
}

/// A project, area or folder, as offered when a name matches more than one.
public struct Candidate: Equatable, Sendable, Codable {
    public var kind: String
    public var id: String
    public var shortId: String
    public var title: String

    public init(project p: Project) { kind = "project"; id = ShortID.full(p.id); shortId = ShortID.of(p.id); title = p.title }
    public init(folder f: Folder) { kind = "folder"; id = ShortID.full(f.id); shortId = ShortID.of(f.id); title = f.title }
    public init(area a: Area) { kind = "area"; id = ShortID.full(a.id); shortId = ShortID.of(a.id); title = a.title }
}

public enum ResolveFailure: Error, Equatable {
    case none
    case ambiguous([Candidate])
}

public enum Resolve {
    public static let builtins: [String: ListID] = [
        "inbox": .inbox, "today": .today, "upcoming": .upcoming, "anytime": .anytime, "someday": .anytime, "logbook": .logbook,
        "deadlines": .deadlines, "repeating": .repeating,
    ]

    /// A built-in list by name, or a project or area by id, by name (case-insensitive), or else by a unique name prefix.
    /// Open projects win over finished ones with the same name.
    /// - Parameter folders: whether a folder will do, which holds notes and no to-dos.
    public static func list(_ name: String, in s: LibrarySnapshot, builtins allowBuiltins: Bool = true, folders: Bool = false) -> Result<ListTarget, ResolveFailure> {
        let key = name.trimmingCharacters(in: .whitespaces)
        if allowBuiltins, let id = builtins[key.lowercased()] { return .success(.builtin(id)) }
        guard !key.isEmpty else { return .failure(.none) }

        let folders = folders ? s.folders : []
        var targets: [ListTarget] = []
        if let hex = ShortID.hex(key) {
            targets = s.projects.filter { ShortID.matches($0.id, hex) }.map(ListTarget.project)
                + s.areas.filter { ShortID.matches($0.id, hex) }.map(ListTarget.area) + folders.filter { ShortID.matches($0.id, hex) }.map(ListTarget.folder)
            if !targets.isEmpty { return pick(targets) }
        }
        func named(_ test: (String) -> Bool) -> [ListTarget] {
            let projects = s.projects.filter { test($0.title) }
            let open = projects.filter(\.isOpen)
            return (open.isEmpty ? projects : open).map(ListTarget.project) + s.areas.filter { test($0.title) }.map(ListTarget.area)
                + folders.filter { test($0.title) }.map(ListTarget.folder)
        }
        let lower = key.lowercased()
        targets = named { $0.lowercased() == lower }
        if targets.isEmpty { targets = named { $0.lowercased().hasPrefix(lower) } }
        return pick(targets)
    }

    private static func pick(_ targets: [ListTarget]) -> Result<ListTarget, ResolveFailure> {
        switch targets.count {
        case 0: return .failure(.none)
        case 1: return .success(targets[0])
        default:
            return .failure(.ambiguous(targets.compactMap {
                switch $0 {
                case .project(let p): Candidate(project: p)
                case .area(let a): Candidate(area: a)
                case .folder(let f): Candidate(folder: f)
                case .builtin: nil
                }
            }))
        }
    }

    public enum TodoMatch: Equatable {
        case one(Todo)
        case many([Todo])
        case none
    }

    /// The to-do `words` name: an id or short id (any state) if one argument looks like one and matches, otherwise
    /// the open to-dos a full-text search for the words finds.
    public static func todo(_ words: [String], in s: LibrarySnapshot, search: (String) -> [Todo]) -> TodoMatch {
        if words.count == 1, let hex = ShortID.hex(words[0]) {
            let byID = s.todos.filter { ShortID.matches($0.id, hex) }
            if byID.count == 1 { return .one(byID[0]) }
            if byID.count > 1 { return .many(byID) }
        }
        let query = words.joined(separator: " ")
        let open = search(query).filter(\.isOpen)
        switch open.count {
        case 0: return .none
        case 1: return .one(open[0])
        default: return .many(open)
        }
    }
}
