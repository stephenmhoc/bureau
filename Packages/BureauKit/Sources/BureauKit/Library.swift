import BureauCore
import BureauEngine
import Foundation
import GRDB
import Observation

/// Where a new to-do goes.
public enum TodoPlacement: Hashable, Sendable {
    case inbox
    case today(evening: Bool)
    case day(Day)
    case someday
    case anytime
    case area(UUID)
    case project(UUID, heading: UUID? = nil)
}

/// The to-do library the views observe: a decoded snapshot of the replica, kept current as it changes, and every
/// change I can make, each turned into an op on the replica's outbox. Changes register their own undo.
@MainActor
@Observable
public final class Library {
    public private(set) var snapshot = LibrarySnapshot()
    /// To-dos completed while their list is on screen. They stay put until the list is left, as in Things.
    public var keepVisible: Set<UUID> = []
    /// The last change that couldn't be made, for an alert. Never contains content.
    public var lastError: String?

    public let store: ReplicaStore
    /// Called after every local change, so sync pushes it promptly.
    @ObservationIgnored public var onLocalChange: @MainActor () -> Void = {}
    @ObservationIgnored public var calendar: Calendar = .current
    @ObservationIgnored public var now: () -> Date = Date.init
    @ObservationIgnored private var observation: AnyDatabaseCancellable?

    public init(store: ReplicaStore) {
        self.store = store
        // Sync changes the replica behind our back; this picks them up. Local changes reload at once instead, so
        // the view never lags a keystroke.
        self.observation = ValueObservation.tracking(Self.fetch).start(in: store.db, scheduling: .immediate) { [weak self] error in
            self?.lastError = "Couldn't read the library: \(error.localizedDescription)"
        } onChange: { [weak self] rows in
            MainActor.assumeIsolated { self?.show(rows) }
        }
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDay() }
        }
    }

    private nonisolated static func fetch(_ db: Database) throws -> [String] {
        try String.fetchAll(db, sql: "SELECT state FROM view WHERE type IN ('area', 'project', 'heading', 'todo') AND deleted = 0")
    }

    private func show(_ rows: [String]) {
        let next = LibrarySnapshot(rows.compactMap { try? JSONDecoder().decode(RecordState.self, from: Data($0.utf8)) })
        if next != snapshot { snapshot = next }
    }

    /// Reads the replica now.
    public func reload() {
        if let rows = try? store.db.read(Self.fetch) { show(rows) }
    }

    /// Bumped at midnight and on waking, so Today, Upcoming and deadlines roll over while the app stays open.
    private var dayTick = 0
    @ObservationIgnored private var dayObserver: (any NSObjectProtocol)?

    public var today: Day {
        _ = dayTick
        return Day(now(), calendar: calendar)
    }

    /// Call when the day may have changed, such as after the Mac wakes.
    public func refreshDay() { dayTick += 1 }

    public func list(_ id: ListID) -> ListContent { snapshot.list(id, today: today, calendar: calendar, keep: keepVisible) }

    public func badge(_ id: ListID) -> Int { snapshot.badge(id, today: today) }

    public func progress(of project: UUID) -> (done: Int, total: Int) { snapshot.progress(of: project) }

    /// To-dos matching every word as a prefix, best first, from the replica's full-text index. Works offline.
    public func search(_ query: String, limit: Int = 100) -> [Todo] {
        guard let refs = try? store.search(query, types: [.todo], limit: limit) else { return [] }
        let byID = Dictionary(snapshot.todos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let found = refs.compactMap { byID[$0.id] }
        // Open to-dos first, keeping the index's ranking within each group.
        return found.filter { !$0.isDone } + found.filter(\.isDone)
    }

    // MARK: To-dos

    /// Makes a to-do and returns its id. `after` puts it just below that to-do; otherwise it goes at the end.
    @discardableResult
    public func addTodo(_ title: String, at placement: TodoPlacement, after: UUID? = nil, fields extra: Fields = [:],
                        undo: UndoManager? = nil) -> UUID? {
        var fields: Fields = ["title": .string(title), "state": "open"]
        switch placement {
        case .inbox, .anytime: break
        case .today(let evening):
            fields["when"] = .string(today.description)
            if evening { fields["evening"] = true }
        case .day(let d): fields["when"] = .string(d.description)
        case .someday: fields["when"] = "someday"
        case .area(let a): fields["area"] = .ref(a)
        case .project(let p, let h):
            fields["project"] = .ref(p)
            if let h { fields["heading"] = .ref(h) }
        }
        fields.merge(extra) { _, new in new }
        let siblings = snapshot.todos.filter { placementMatches($0, placement) }
        fields["sortKey"] = .string(key(after: after, in: siblings.map(\.sortKey), ids: siblings.map(\.id)))
        if case .today = placement {
            let todays = list(.today).allTodos
            fields["todayKey"] = .string(key(after: after, in: todays.map { $0.todayKey ?? "" }.filter { !$0.isEmpty }, ids: []))
        }
        let id = UUID.v7()
        let ref = RecordRef(.todo, id)
        guard run({ try store.perform(.create(fields.filter { !$0.value.isNull }), on: ref) }) else { return nil }
        undo?.registerUndo(withTarget: self) { lib in lib.delete(ref, undo: undo) }
        undo?.setActionName("New To-Do")
        return id
    }

    /// Changes fields of any record, registering the reverse with `undo`.
    public func set(_ ref: RecordRef, _ fields: Fields, undo: UndoManager? = nil, action: String? = nil) {
        guard let before = try? store.record(ref) else { return }
        var previous: Fields = [:]
        for key in fields.keys { previous[key] = before.fields[key] ?? .null }
        guard previous != fields else { return }
        guard run({ try store.perform(.set(fields), on: ref) }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.set(ref, previous, undo: undo, action: action) }
        if let action { undo?.setActionName(action) }
    }

    public func complete(_ id: UUID, canceled: Bool = false, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        keepVisible.insert(id)
        set(t.ref, ["state": .string(canceled ? "canceled" : "completed"), "completedAt": .string(ISO.string(now())),
                    "completedBy": .string(store.actor.description)],
            undo: undo, action: canceled ? "Cancel To-Do" : "Complete To-Do")
        if !canceled, t.isRepeating, let next = nextRepeat(of: t) {
            addTodo(t.title, at: placement(of: t), after: t.id, fields: next, undo: undo)
        }
    }

    public func reopen(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        set(t.ref, ["state": "open", "completedAt": nil, "completedBy": nil], undo: undo, action: "Reopen To-Do")
    }

    public func toggleDone(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        t.isDone ? reopen(id, undo: undo) : complete(id, undo: undo)
    }

    /// Sets When. nil clears it (Anytime, or Inbox when the to-do has no list).
    public func setWhen(_ ids: [UUID], _ when: WhenChoice?, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Change When") }
        for id in ids {
            guard let t = snapshot.todo(id) else { continue }
            var f: Fields = ["evening": false]
            switch when {
            case nil: f["when"] = nil
            case .someday: f["when"] = "someday"
            case .day(let d, let evening):
                f["when"] = .string(d.description)
                f["evening"] = .bool(evening && d == today)
            }
            // Moving into Today puts it at the end of Today's order.
            if case .day(let d, _)? = when, d <= today, !(t.when.map { $0 <= today } ?? false) {
                let last = list(.today).allTodos.compactMap(\.todayKey).max()
                f["todayKey"] = .string((try? SortKey.between(last, nil)) ?? "V")
            }
            set(t.ref, f, undo: undo)
        }
    }

    public func setDeadline(_ id: UUID, _ day: Day?, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        set(t.ref, ["deadline": day.map { .string($0.description) } ?? nil], undo: undo, action: "Change Deadline")
    }

    /// Moves to-dos to another list. Clears the old place so a to-do is only ever in one.
    public func move(_ ids: [UUID], to placement: TodoPlacement, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Move") }
        for id in ids {
            guard let t = snapshot.todo(id) else { continue }
            var f: Fields
            switch placement {
            // A date keeps the to-do in its list.
            case .today(let evening): f = ["when": .string(today.description), "evening": .bool(evening)]
            case .day(let d): f = ["when": .string(d.description), "evening": false]
            case .someday: f = ["when": "someday", "evening": false]
            case .anytime: f = ["when": nil, "evening": false]
            // A list replaces the old one. The Inbox is no list and no date.
            case .inbox: f = ["area": nil, "project": nil, "heading": nil, "when": nil, "evening": false]
            case .area(let a): f = ["area": .ref(a), "project": nil, "heading": nil]
            case .project(let p, let h): f = ["area": nil, "project": .ref(p), "heading": h.map { .ref($0) } ?? nil]
            }
            switch placement {
            case .inbox, .area, .project:
                let siblings = snapshot.todos.filter { placementMatches($0, placement) && $0.id != id }
                f["sortKey"] = .string(key(after: nil, in: siblings.map(\.sortKey), ids: []))
            default: break
            }
            set(t.ref, f, undo: undo)
        }
    }

    /// Reorders to-dos, keeping them in the order given, between two neighbours as shown on screen.
    /// - Parameter today: reorder Today's own order rather than the to-dos' list order.
    public func reorder(_ ids: [UUID], after previous: UUID?, before next: UUID?, today: Bool, undo: UndoManager? = nil) {
        let field = today ? "todayKey" : "sortKey"
        func k(_ id: UUID?) -> String? {
            guard let id, let t = snapshot.todo(id) else { return nil }
            return today ? t.todayKey : t.sortKey
        }
        var lo = k(previous), hi = k(next)
        if let l = lo, let h = hi, l >= h { hi = nil }   // ties or missing keys: place after the previous one
        if lo == "" { lo = nil }
        guard let keys = try? SortKey.keys(ids.count, after: lo, before: hi) else { return }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Reorder") }
        for (id, key) in zip(ids, keys) {
            guard let t = snapshot.todo(id) else { continue }
            set(t.ref, [field: .string(key)], undo: undo)
        }
    }

    public func delete(_ ref: RecordRef, undo: UndoManager? = nil) {
        guard run({ try store.perform(.delete, on: ref) }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.restore(ref, undo: undo) }
        undo?.setActionName("Delete")
    }

    public func restore(_ ref: RecordRef, undo: UndoManager? = nil) {
        guard run({ try store.perform(.restore, on: ref) }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.delete(ref, undo: undo) }
    }

    /// Accepts an agent's suggested to-do onto my list, at the end, as the design says agents can't reorder my lists.
    public func accept(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        let siblings = snapshot.todos.filter { $0.isOpen && $0.project == t.project && $0.area == t.area && $0.heading == t.heading }
        var f: Fields = ["state": "open", "sortKey": .string(key(after: nil, in: siblings.map(\.sortKey), ids: []))]
        if t.when.map({ $0 <= today }) ?? false {
            let last = list(.today).allTodos.compactMap(\.todayKey).max()
            f["todayKey"] = .string((try? SortKey.between(last, nil)) ?? "V")
        }
        set(t.ref, f, undo: undo, action: "Add To-Do")
    }

    public func dismiss(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        set(t.ref, ["state": "dismissed"], undo: undo, action: "Not Now")
    }

    public func setChecklist(_ id: UUID, _ items: [ChecklistItem], undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        set(t.ref, ["checklist": ChecklistItem.value(items)], undo: undo, action: "Change Checklist")
    }

    public func setTags(_ id: UUID, _ tags: [String], undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        set(t.ref, ["tags": tags.isEmpty ? nil : .array(tags.map { .string($0) })], undo: undo, action: "Change Tags")
    }

    /// Every tag in use, for completion.
    public var allTags: [String] { Array(Set(snapshot.todos.flatMap(\.tags))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }

    // MARK: Areas, projects, headings

    @discardableResult
    public func addArea(_ title: String, undo: UndoManager? = nil) -> UUID? {
        create(.area, ["title": .string(title), "sortKey": .string(key(after: nil, in: snapshot.areas.map(\.sortKey), ids: []))],
               undo: undo, action: "New Area")
    }

    @discardableResult
    public func addProject(_ title: String, area: UUID?, undo: UndoManager? = nil) -> UUID? {
        var f: Fields = ["title": .string(title), "status": "open",
                         "sortKey": .string(key(after: nil, in: snapshot.projects.filter { $0.area == area }.map(\.sortKey), ids: []))]
        if let area { f["area"] = .ref(area) }
        return create(.project, f, undo: undo, action: "New Project")
    }

    @discardableResult
    public func addHeading(_ title: String, project: UUID, undo: UndoManager? = nil) -> UUID? {
        create(.heading, ["title": .string(title), "project": .ref(project),
                          "sortKey": .string(key(after: nil, in: snapshot.headings.filter { $0.project == project }.map(\.sortKey), ids: []))],
               undo: undo, action: "New Heading")
    }

    public func rename(_ ref: RecordRef, _ title: String, undo: UndoManager? = nil) {
        set(ref, ["title": .string(title)], undo: undo, action: "Rename")
    }

    public func completeProject(_ id: UUID, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Complete Project") }
        for t in snapshot.todos where snapshot.projectID(of: t) == id && t.isOpen { complete(t.id, undo: undo) }
        set(RecordRef(.project, id), ["status": "completed"], undo: undo)
    }

    /// Reorders areas, projects or headings, given the neighbours as shown.
    public func reorderRecord(_ ref: RecordRef, after previous: String?, before next: String?, undo: UndoManager? = nil) {
        var hi = next
        if let l = previous, let h = next, l >= h { hi = nil }
        guard let k = try? SortKey.between(previous?.isEmpty == true ? nil : previous, hi) else { return }
        set(ref, ["sortKey": .string(k)], undo: undo, action: "Reorder")
    }

    // MARK: Internals

    @discardableResult
    private func create(_ type: RecordType, _ fields: Fields, undo: UndoManager?, action: String) -> UUID? {
        let ref = RecordRef(type, .v7())
        guard run({ try store.perform(.create(fields), on: ref) }) else { return nil }
        undo?.registerUndo(withTarget: self) { lib in lib.delete(ref, undo: undo) }
        undo?.setActionName(action)
        return ref.id
    }

    private func run(_ body: () throws -> Op) -> Bool {
        do {
            _ = try body()
            reload()
            onLocalChange()
            return true
        } catch {
            lastError = "That change couldn't be made (\(error))."
            return false
        }
    }

    /// A sort key at the end, or just after one id.
    private func key(after: UUID?, in keys: [String], ids: [UUID]) -> String {
        let sorted = keys.filter { !$0.isEmpty }.sorted()
        if let after, let i = ids.firstIndex(of: after) {
            let mine = keys[i]
            let next = sorted.first { $0 > mine }
            if let k = try? SortKey.between(mine.isEmpty ? nil : mine, next) { return k }
        }
        return (try? SortKey.between(sorted.last, nil)) ?? "V"
    }

    private func placementMatches(_ t: Todo, _ p: TodoPlacement) -> Bool {
        switch p {
        case .area(let a): t.area == a && t.project == nil
        case .project(let pr, let h): t.project == pr && t.heading == h
        default: t.area == nil && t.project == nil && t.heading == nil
        }
    }

    private func placement(of t: Todo) -> TodoPlacement {
        if let h = t.heading, let p = snapshot.heading(h)?.project { return .project(p, heading: h) }
        if let p = t.project { return .project(p) }
        if let a = t.area { return .area(a) }
        return .anytime
    }

    /// The fields of a repeating to-do's next copy, or nil when the rule has ended.
    private func nextRepeat(of t: Todo) -> Fields? {
        guard let raw = t.repeatRule, var rule = RepeatRule(raw) else { return nil }
        // Rules made before deadlines were tracked keep the gap the to-do had.
        if rule.deadlineOffset == nil, let d = t.deadline, let w = t.when { rule.deadlineOffset = w.days(until: d, calendar: calendar) }
        guard let next = rule.next(completedOn: today, previousWhen: t.when, calendar: calendar) else { return nil }
        var f: Fields = ["when": .string(next.when.description), "repeat": next.rule.value]
        if let d = next.deadline { f["deadline"] = .string(d.description) }
        if let r = next.rule.reminder,
           let at = calendar.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: next.when.date(calendar: calendar)) {
            f["reminder"] = .string(ISO.string(at))
        }
        if !t.notes.isEmpty { f["notes"] = .string(t.notes) }
        if !t.tags.isEmpty { f["tags"] = .array(t.tags.map { .string($0) }) }
        if !t.checklist.isEmpty { f["checklist"] = ChecklistItem.value(t.checklist.map { ChecklistItem(title: $0.title) }) }
        if t.evening { f["evening"] = true }
        return f
    }
}

/// A When choice from the picker or Quick Entry.
public enum WhenChoice: Hashable, Sendable {
    case day(Day, evening: Bool = false)
    case someday
}
