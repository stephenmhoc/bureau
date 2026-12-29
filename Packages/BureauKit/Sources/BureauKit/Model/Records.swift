import BureauCore
import Foundation

/// Typed views of records, decoded from `RecordState`. Writing always goes back through ops; these are read-only.

public struct ChecklistItem: Hashable, Sendable, Identifiable, Codable {
    public var id: UUID
    public var title: String
    public var done: Bool

    public init(id: UUID = .v7(), title: String, done: Bool = false) {
        self.id = id
        self.title = title
        self.done = done
    }

    /// - Parameter fallback: the id for an item stored without one, as an agent or an older client may write it. It's
    ///   derived from the to-do and the item's place, so the item compares equal from one read to the next.
    init?(_ value: Value, fallback: @autoclosure () -> UUID) {
        guard case .object(let o) = value, let title = o["title"]?.string else { return nil }
        id = o["id"]?.string.flatMap(UUID.init(uuidString:)) ?? fallback()
        self.title = title
        done = o["done"]?.bool ?? false
    }

    var value: Value { .object(["id": .ref(id), "title": .string(title), "done": .bool(done)]) }

    static func list(_ value: Value?, of todo: UUID) -> [ChecklistItem] {
        guard case .array(let items)? = value else { return [] }
        return items.enumerated().compactMap { i, item in ChecklistItem(item, fallback: .derived(from: todo, "checklist/\(i)")) }
    }

    static func value(_ items: [ChecklistItem]) -> Value { items.isEmpty ? .null : .array(items.map(\.value)) }
}

public struct Todo: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var notes: String
    public var state: TodoState
    /// `when`: a day, or nil for no date. Anytime chosen on purpose is `isAnytime`.
    public var when: Day?
    /// Stored as `when: "anytime"`: no date, but sorted out of the Inbox. Only matters for a to-do with no list.
    /// `someday`, from when there was such a list or from an older app, reads the same.
    public var isAnytime: Bool
    public var evening: Bool
    public var deadline: Day?
    public var reminder: Date?
    public var area: UUID?
    public var project: UUID?
    public var heading: UUID?
    public var sortKey: String
    public var todayKey: String?
    public var needsYou: Bool
    public var assignee: String?
    /// How the agent it was given to is getting on: its latest line, what it last asked, my latest word to it, and the note it made.
    public var progress: String?
    public var question: String?
    public var reply: String?
    public var result: UUID?
    /// It has said how it's going since my last word to it, which it keeps for its next conversation.
    public var hasGoneOn: Bool
    public var repeatRule: Value?
    public var checklist: [ChecklistItem]
    public var tags: [String]
    public var completedAt: Date?
    public var completedBy: Actor?
    /// Where it came from, for what was brought in from elsewhere.
    public var source: String?
    public var createdBy: Actor
    public var updatedBy: Actor

    public var createdAt: Date { id.madeAt ?? .distantPast }
    public var ref: RecordRef { RecordRef(.todo, id) }
    public var isOpen: Bool { state == .open }
    public var isDone: Bool { state == .completed || state == .canceled }
    public var isRepeating: Bool { repeatRule.map { !$0.isNull } ?? false }
    /// In the Inbox: no list and no `when` at all, not even Anytime.
    public var inInbox: Bool { area == nil && project == nil && heading == nil && when == nil && !isAnytime }
    /// `when` as stored.
    public var whenValue: Value {
        if let when { return .string(when.description) }
        return isAnytime ? "anytime" : .null
    }
    /// Made by an agent rather than me.
    public var agentName: String? { createdBy.agentName }

    public init?(_ s: RecordState) {
        guard s.ref.type == .todo, !s.deleted else { return nil }
        let f = s.fields
        id = s.ref.id
        title = f["title"]?.string ?? ""
        notes = f["notes"]?.string ?? ""
        state = f["state"]?.string.flatMap(TodoState.init(rawValue:)) ?? .open
        let w = f["when"]?.string
        isAnytime = w == "anytime" || w == "someday"
        when = w.flatMap(Day.init)
        evening = f["evening"]?.bool ?? false
        deadline = f["deadline"]?.string.flatMap(Day.init)
        reminder = f["reminder"]?.string.flatMap(ISO.date)
        area = f["area"]?.string.flatMap(UUID.init(uuidString:))
        project = f["project"]?.string.flatMap(UUID.init(uuidString:))
        heading = f["heading"]?.string.flatMap(UUID.init(uuidString:))
        sortKey = f["sortKey"]?.string ?? ""
        todayKey = f["todayKey"]?.string
        needsYou = f["needsYou"]?.bool ?? false
        assignee = f["assignee"]?.string
        func words(_ key: String) -> String? { f[key]?.string.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } }
        (progress, question, reply) = (words("progress"), words("question"), words("reply"))
        result = f["result"]?.string.flatMap(UUID.init(uuidString:))
        hasGoneOn = progress != nil && (s.clocks["progress"] ?? .zero) > (s.clocks["reply"] ?? .zero)
        repeatRule = f["repeat"].flatMap { $0.isNull ? nil : $0 }
        checklist = ChecklistItem.list(f["checklist"], of: s.ref.id)
        tags = (f["tags"].flatMap { if case .array(let a) = $0 { a.compactMap(\.string) } else { nil } }) ?? []
        completedAt = f["completedAt"]?.string.flatMap(ISO.date)
        completedBy = f["completedBy"]?.string.flatMap(Actor.init)
        source = f["source"]?.string
        createdBy = s.createdBy
        updatedBy = s.updatedBy
    }
}

public enum ProjectStatus: String, Sendable { case open, completed, canceled }

public struct Project: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var notes: String
    public var area: UUID?
    public var status: ProjectStatus
    public var when: Day?
    public var deadline: Day?
    public var sortKey: String
    public var createdBy: Actor

    public var ref: RecordRef { RecordRef(.project, id) }
    public var isOpen: Bool { status == .open }

    public init?(_ s: RecordState) {
        guard s.ref.type == .project, !s.deleted else { return nil }
        let f = s.fields
        id = s.ref.id
        title = f["title"]?.string ?? ""
        notes = f["notes"]?.string ?? ""
        area = f["area"]?.string.flatMap(UUID.init(uuidString:))
        status = f["status"]?.string.flatMap(ProjectStatus.init(rawValue:)) ?? .open
        when = f["when"]?.string.flatMap(Day.init)
        deadline = f["deadline"]?.string.flatMap(Day.init)
        sortKey = f["sortKey"]?.string ?? ""
        createdBy = s.createdBy
    }
}

public struct Area: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var sortKey: String

    public var ref: RecordRef { RecordRef(.area, id) }

    public init?(_ s: RecordState) {
        guard s.ref.type == .area, !s.deleted, !NoteFolder.isFolder(s) else { return nil }
        id = s.ref.id
        title = s.fields["title"]?.string ?? ""
        sortKey = s.fields["sortKey"]?.string ?? ""
    }
}

/// A folder of notes. It's stored as an area that `holds` notes, so a note says it's in one with its `area`.
public struct NoteFolder: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var sortKey: String

    public var ref: RecordRef { RecordRef(.area, id) }

    public init?(_ s: RecordState) {
        guard s.ref.type == .area, !s.deleted, Self.isFolder(s) else { return nil }
        id = s.ref.id
        title = s.fields["title"]?.string ?? ""
        sortKey = s.fields["sortKey"]?.string ?? ""
    }

    /// Whether an area's record, in the Trash or not, is a folder's.
    public static func isFolder(_ s: RecordState) -> Bool { s.ref.type == .area && s.fields["holds"]?.string == "notes" }
}

public struct Heading: Hashable, Sendable, Identifiable {
    public var id: UUID
    public var title: String
    public var project: UUID
    public var archived: Bool
    public var sortKey: String

    public var ref: RecordRef { RecordRef(.heading, id) }

    public init?(_ s: RecordState) {
        guard s.ref.type == .heading, !s.deleted, let p = s.fields["project"]?.string.flatMap(UUID.init(uuidString:)) else { return nil }
        id = s.ref.id
        title = s.fields["title"]?.string ?? ""
        project = p
        archived = s.fields["archived"]?.bool ?? false
        sortKey = s.fields["sortKey"]?.string ?? ""
    }
}

/// Orders by sort key, then id, as every device must.
func byKey<T>(_ key: KeyPath<T, String>, _ id: KeyPath<T, UUID>) -> (T, T) -> Bool {
    { a, b in a[keyPath: key] != b[keyPath: key] ? a[keyPath: key] < b[keyPath: key] : a[keyPath: id].uuidString < b[keyPath: id].uuidString }
}

enum ISO {
    nonisolated(unsafe) static let plain: ISO8601DateFormatter = ISO8601DateFormatter()
    nonisolated(unsafe) static let fractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
    static func date(_ s: String) -> Date? { plain.date(from: s) ?? fractional.date(from: s) }
    static func string(_ d: Date) -> String { plain.string(from: d) }
}
