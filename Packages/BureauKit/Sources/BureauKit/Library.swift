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
    case anytime
    case area(UUID)
    case project(UUID, heading: UUID? = nil)
}

/// The to-do library the views observe: a decoded snapshot of the replica, kept current as it changes, and every
/// change I can make, each turned into an op on the replica's outbox. Changes register their own undo.
///
/// What a window shows on top of this (completed rows kept for a moment, its own errors, drops and the other commands
/// on a list) is `ListSession`, one per window, so windows don't disturb each other.
@MainActor
@Observable
public final class Library {
    public private(set) var snapshot = LibrarySnapshot()
    /// The last change that couldn't be made, for callers outside a `ListSession` (such as the CLI), or for changes
    /// made outside `reportingErrors(to:_:)`. Never contains content.
    public var lastError: String?

    /// Done to-dos completed before this have gone to the Logbook, in every window. Under "Manually" and "Daily"
    /// windows keep only what was completed since, so Log Completed holds in every window and across launches.
    public var loggedThrough: Date? {
        didSet { logbookDefaults?.set(loggedThrough, forKey: Self.loggedThroughKey) }
    }
    /// Where `loggedThrough` is kept between launches. Setting it reads the saved value back.
    @ObservationIgnored public var logbookDefaults: UserDefaults? {
        didSet { loggedThrough = logbookDefaults?.object(forKey: Self.loggedThroughKey) as? Date }
    }
    public static let loggedThroughKey = "logbookLoggedThrough"

    /// How this device shows notes: the order of its lists, and where I was in each note. Never synced.
    public let notesHere = NotesHere()
    @ObservationIgnored let titleOrder = TitleOrder()

    public let store: ReplicaStore
    /// Called after every local change, so sync pushes it promptly.
    @ObservationIgnored public var onLocalChange: @MainActor () -> Void = {}
    @ObservationIgnored public var calendar: Calendar = .autoupdatingCurrent
    @ObservationIgnored public var now: () -> Date = Date.init
    @ObservationIgnored private var observation: AnyDatabaseCancellable?
    /// The database's change counters when the snapshot was last read, to skip reading again when nothing changed.
    /// Observed by what reads the Trash, since the snapshot leaves that out and doesn't change when it's emptied.
    private(set) var loadedVersion: String?
    /// The device's scope as of `loadedVersion`: see `scope`.
    @ObservationIgnored private var readScope: (version: String, scope: Scope?)?

    /// What this device may see, or nil if no server has said. Views ask while they draw, so it's read once for each change.
    var scope: Scope? {
        let version = loadedVersion
        if let readScope, readScope.version == version { return readScope.scope }
        let scope = try? store.scope()
        if let version { readScope = (version, scope) }
        return scope
    }
    /// Each record's state as last decoded, by its JSON, so a whole reload decodes only the records that changed.
    @ObservationIgnored private var decoded: [String: (json: String, state: RecordState)] = [:]
    /// Which of this connection's changes the snapshot has. nil when they aren't tracked and it's always read whole.
    @ObservationIgnored private var seenChange: Int64?
    /// SQLite's count of other processes' writes when it was last read.
    @ObservationIgnored private var seenElsewhere = 0
    @ObservationIgnored private var errorSinks: [@MainActor (String) -> Void] = []

    /// To-dos done before this are left out; nil reads them all.
    @ObservationIgnored private let doneSince: Date?

    /// With `doneSince`, to-dos completed or canceled before it are left out, so an app extension, which has little
    /// memory, doesn't read a Logbook of thousands to change one to-do.
    /// - Parameter observes: false for a caller that writes the replica itself and says when to `reload()`: taking in a
    ///   library page by page, it would otherwise be read again after every page.
    public init(store: ReplicaStore, doneSince: Date? = nil, observes: Bool = true) {
        self.store = store
        self.doneSince = doneSince
        do {
            try store.db.write { try ChangedRecords.watch($0) }
            seenChange = 0
        } catch {}   // slower, but as right
        reload()
        guard observes else { return }
        // One way in: every change to what the device shows, made here, by sync or by another process, ends in
        // `reload()`, which reads the replica as it is now. Changes made here reload at once, so the view never lags a
        // keystroke; the rest arrive through this observation, which only says that something changed. Because the
        // reload reads the latest state rather than carrying a value from the time of the change, a late
        // notification can never put an older state back on screen.
        // The whole database is tracked: SQLite reports no row changes for WITHOUT ROWID tables such as `view`, so
        // observing that table alone would miss them. A write that leaves `view` alone costs one cheap read.
        observation = DatabaseRegionObservation(tracking: .fullDatabase).start(in: store.db) { _ in
        } onChange: { [weak self] _ in
            Task { @MainActor in self?.reload() }
        }
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDay() }
        }
        zoneObserver = NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshDay() }
        }
    }

    /// Reads the replica, if it changed since the last read. Cheap when nothing did.
    public func reload() {
        let known = loadedVersion, seen = seenChange, elsewhere = seenElsewhere
        // `keys`: the records that changed, when only those were read.
        let read: (version: String, elsewhere: Int, last: Int64?, rows: [Row]?, keys: [String]?)
        do {
            read = try store.db.read { db in
                // `total_changes` counts this connection's writes, `data_version` other processes' (the CLI's).
                let others = try Int.fetchOne(db, sql: "PRAGMA data_version") ?? 0
                let version = "\(try Int.fetchOne(db, sql: "SELECT total_changes()") ?? 0)/\(others)"
                guard version != known else { return (version, others, seen, nil, nil) }
                let last = try seen.map { _ in try ChangedRecords.last(db) }
                if let seen, known != nil, others == elsewhere {
                    let keys = try String.fetchAll(db, sql: "SELECT type || '/' || id FROM shown_changes WHERE n > ?", arguments: [seen])
                    // A sync that brought a lot is quicker read whole.
                    if keys.count <= 200 { return (version, others, last, try LibrarySnapshot.rows(db, doneSince: doneSince, changedSince: seen), keys) }
                }
                return (version, others, last, try LibrarySnapshot.rows(db, doneSince: doneSince), nil)
            }
        } catch {
            report("Couldn't read the library: \(error.localizedDescription)")
            return
        }
        guard let rows = read.rows else { return }
        (loadedVersion, seenElsewhere, seenChange) = (read.version, read.elsewhere, read.last)
        defer {
            for session in noteSessions.allObjects { session.refresh() }
            settleCopies()
        }
        if let keys = read.keys { return take(rows, changed: keys) }
        var next: [String: (json: String, state: RecordState)] = [:]
        next.reserveCapacity(rows.count)
        for row in rows {
            let key = "\(row["type"] as String)/\(row["id"] as String)", json: String = row["state"]
            if let old = decoded[key], old.json == json {
                next[key] = old
            } else if let state = try? JSONDecoder().decode(RecordState.self, from: Data(json.utf8)) {
                next[key] = (json, state)
            }
        }
        decoded = next
        let shown = LibrarySnapshot(next.values.map(\.state))
        if shown != snapshot { snapshot = shown }
        forgetPurgedPlaces()
    }

    /// Brings in only the records that changed: `rows` has those that show, and what's in `changed` alone doesn't any more.
    private func take(_ rows: [Row], changed: [String]) {
        var gone: [String: RecordRef] = [:], new: [RecordState] = []
        for key in changed { gone[key] = decoded.removeValue(forKey: key)?.state.ref }
        for row in rows {
            let key = "\(row["type"] as String)/\(row["id"] as String)", json: String = row["state"]
            guard let state = try? JSONDecoder().decode(RecordState.self, from: Data(json.utf8)) else { continue }
            decoded[key] = (json, state)
            gone[key] = nil
            new.append(state)
        }
        switch snapshot.changes(from: new, gone: Array(gone.values)) {
        case .some(let few): if !few.isEmpty { snapshot.apply(few) }
        // Lists changed, and with them where other things show.
        case nil: snapshot = LibrarySnapshot(decoded.values.map(\.state))
        }
        if changed.contains(where: { $0.hasPrefix("note/") && decoded[$0] == nil }) { forgetPurgedPlaces() }
    }

    /// The notes open in any window, one session each, so two windows on a note edit the same text.
    @ObservationIgnored let noteSessions = NSHashTable<NoteSession>.weakObjects()

    /// Where notes' revisions are read. nil when there's no server.
    @ObservationIgnored public var revisions: (any RevisionSource)?
    /// Texts of mine that clashed with another version, by note, whose choice has been made here and not yet for the
    /// conflict copies the server made of them.
    @ObservationIgnored var chosen: [RecordRef: Set<String>] = [:]
    @ObservationIgnored var settling: Task<Void, Never>?

    /// Bumped at midnight, on waking and in a new time zone, so Today, Upcoming and deadlines roll over while the app stays open.
    private var dayTick = 0
    @ObservationIgnored private var dayObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var zoneObserver: (any NSObjectProtocol)?

    public var today: Day {
        _ = dayTick
        return Day(now(), calendar: calendar)
    }

    /// Call when the day may have changed, such as after the Mac wakes.
    public func refreshDay() { dayTick += 1 }

    /// A list as Things shows it. `keep` and `completedSince` keep done to-dos in place, and `groupsToday` groups Today
    /// by project or area; see `LibrarySnapshot.list`.
    public func list(_ id: ListID, keep: Set<UUID> = [], completedSince: Date? = nil, groupsToday: Bool = false) -> ListContent {
        snapshot.list(id, today: today, calendar: calendar, keep: keep, completedSince: completedSince, groupsToday: groupsToday)
    }

    public func badge(_ id: ListID) -> Int { snapshot.badge(id, today: today) }

    public func progress(of project: UUID) -> (done: Int, total: Int) { snapshot.progress(of: project) }

    /// A project's completed and canceled to-dos, most recent first: what "Show N logged items" shows at its end.
    public func logged(inProject id: UUID) -> [Todo] { snapshot.logged(inProject: id) }

    /// How many to-dos `logged(inProject:)` has, for "Show N logged items".
    public func loggedCount(inProject id: UUID) -> Int { snapshot.todos.count { $0.isDone && snapshot.projectID(of: $0) == id } }

    /// A project's open to-dos with a When after today, by date, for "Hide later items". `list(.project(id))` shows
    /// them in place under their headings.
    public func later(inProject id: UUID) -> [Todo] { snapshot.later(inProject: id, today: today) }

    /// To-dos matching every word as a prefix, best first, from the replica's full-text index. Works offline.
    public func search(_ query: String, limit: Int = 100) -> [Todo] {
        guard let refs = try? store.search(query, types: [.todo], limit: limit) else { return [] }
        let found = refs.compactMap { snapshot.todo($0.id) }
        // Open to-dos first, keeping the index's ranking within each group.
        return found.filter { !$0.isDone } + found.filter(\.isDone)
    }

    /// Sends errors from changes made in `body` to `sink` rather than `lastError`, so each window shows only its own.
    public func reportingErrors<T>(to sink: @escaping @MainActor (String) -> Void, _ body: () throws -> T) rethrows -> T {
        errorSinks.append(sink)
        defer { errorSinks.removeLast() }
        return try body()
    }

    // MARK: To-dos

    /// Makes a to-do and returns its id. `after` puts it just below that to-do; otherwise it goes at the end.
    @discardableResult
    public func addTodo(_ title: String, at placement: TodoPlacement, after: UUID? = nil, fields extra: Fields = [:],
                        undo: UndoManager? = nil) -> UUID? {
        guard let ref = createTodo(RecordRef(.todo, .v7()), title, at: placement, after: after, fields: extra) else { return nil }
        registerCreation(ref, undo: undo, action: "New To-Do")
        return ref.id
    }

    /// The fields of a new to-do at `placement`, then `extra`, made as `ref`.
    private func createTodo(_ ref: RecordRef, _ title: String, at placement: TodoPlacement, after: UUID?, fields extra: Fields) -> RecordRef? {
        var fields: Fields = ["title": .string(title), "state": "open"]
        switch placement {
        case .inbox, .anytime: break
        case .today(let evening):
            fields["when"] = .string(today.description)
            if evening { fields["evening"] = true }
        case .day(let d): fields["when"] = .string(d.description)
        case .area(let a): fields["area"] = .ref(a)
        case .project(let p, let h):
            fields["project"] = .ref(p)
            if let h { fields["heading"] = .ref(h) }
        }
        fields.merge(extra) { _, new in new }
        fields.merge(homeFields(for: .todo, fields)) { _, new in new }
        let isUnfiled = ["area", "project", "heading"].allSatisfy { (fields[$0] ?? .null).isNull }
        let isSorted = placement == .anytime || !(fields["when"] ?? .null).isNull
        if fields["when"] == "anytime" { fields["when"] = .null }
        if isUnfiled, isSorted, let home = defaultArea { fields["area"] = .ref(home) }
        // Whatever put it there, it goes in that list's order.
        func id(_ field: String) -> UUID? { fields[field]?.string.flatMap(UUID.init(uuidString:)) }
        let list = id("project").map { TodoPlacement.project($0, heading: id("heading")) } ?? id("area").map { .area($0) } ?? .inbox
        let siblings = snapshot.todos.filter { placementMatches($0, list) }
        fields["sortKey"] = .string(key(after: after, in: siblings.map(\.sortKey), ids: siblings.map(\.id)))
        if case .today = placement {
            fields["todayKey"] = .string(endOfToday())
        }
        let create = fields.filter { !$0.value.isNull }
        guard run({ _ = try store.perform(.create(create), on: ref) }) else { return nil }
        return ref
    }

    /// Changes fields of any record, registering the reverse with `undo`.
    public func set(_ ref: RecordRef, _ fields: Fields, undo: UndoManager? = nil, action: String? = nil) {
        guard let before = try? store.record(ref) else { return }
        var previous: Fields = [:]
        for key in fields.keys { previous[key] = before.fields[key] ?? .null }
        guard previous != fields else { return }
        guard run({ _ = try store.perform(.set(fields), on: ref) }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.set(ref, previous, undo: undo, action: action) }
        if let action { undo?.setActionName(action) }
    }

    /// Completes or cancels a to-do. A repeating one makes its next copy either way, as Things continues the series
    /// when an instance is canceled, unless `repeats` is false (completing its project ends it there).
    public func complete(_ id: UUID, canceled: Bool = false, repeats: Bool = true, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(canceled ? "Cancel To-Do" : "Complete To-Do") }
        set(t.ref, ["state": .string(canceled ? "canceled" : "completed"), "completedAt": .string(ISO.string(now())),
                    "completedBy": .string(store.actor.description)], undo: undo)
        if repeats, t.isRepeating { makeNextCopy(of: t, undo: undo) }
    }

    /// Reopens a done to-do. A repeating one takes back the next copy it made, if nobody has touched that copy since.
    public func reopen(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Reopen To-Do") }
        set(t.ref, ["state": "open", "completedAt": nil, "completedBy": nil], undo: undo)
        if t.isRepeating, let copy = nextCopyRef(of: t), let s = try? store.record(copy),
           !s.deleted, s.fields["state"]?.string == TodoState.open.rawValue, Self.untouched(s) {
            takeBack(s.ref, undo: undo)
        }
    }

    public func toggleDone(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        t.isDone ? reopen(id, undo: undo) : complete(id, undo: undo)
    }

    /// Sets When. nil and `.anytime` clear the date. One in the Inbox goes to the default area with its date, or by being
    /// started anytime: the Inbox is for what I haven't looked at yet. It stays where there's no area to go to.
    /// A reminder goes with it, to `time` or else the same time on the new day, and is cleared when there's no day.
    public func setWhen(_ ids: [UUID], _ when: WhenChoice?, at time: TimeOfDay? = nil, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Change When") }
        for id in ids {
            guard let t = snapshot.todo(id) else { continue }
            var f: Fields = ["evening": false]
            switch when {
            case nil, .anytime:
                f["when"] = .null
                if t.focus { f["focus"] = false }
            case .day(let d, let evening):
                f["when"] = .string(d.description)
                f["evening"] = .bool(evening && d == today)
                if t.focus, d > today || evening && d == today { f["focus"] = false }
            }
            if case .day(let d, _)? = when { moveReminder(of: t, to: d, &f) } else { moveReminder(of: t, to: nil, &f) }
            if let time, case .day(let d, _)? = when,
               let at = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: d.date(calendar: calendar)) {
                f["reminder"] = .string(ISO.string(at))
            }
            // Moving into Today puts it at the end of Today's order.
            if case .day(let d, _)? = when, d <= today, !(t.when.map { $0 <= today } ?? false) {
                f["todayKey"] = .string(endOfToday(except: id))
            }
            if when != nil { fileInDefaultArea(t, &f) }
            set(t.ref, f, undo: undo)
        }
    }

    /// Puts to-dos first in Today, or back among the rest. One that isn't in Today comes into it.
    public func setFocus(_ ids: [UUID], _ on: Bool, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(on ? "Focus" : "Remove from Focus") }
        for t in ids.compactMap(snapshot.todo) where t.focus != on && (t.isOpen || !on) {
            if on, !t.isDue(by: today), !t.needsMe { setWhen([t.id], .day(today), undo: undo) }
            set(t.ref, ["focus": .bool(on)], undo: undo)
        }
    }

    public func setPriority(_ ids: [UUID], _ priority: Priority?, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Change Priority") }
        for t in ids.compactMap(snapshot.todo) where t.priority != priority { set(t.ref, ["priority": priority.map { .string($0.rawValue) } ?? .null], undo: undo) }
    }

    /// Adds to `f` a to-do's way out of the Inbox, to the end of the default area.
    private func fileInDefaultArea(_ t: Todo, _ f: inout Fields) {
        guard t.inInbox, let home = defaultArea else { return }
        f["area"] = .ref(home)
        // Set as well where the snapshot leaves out a list that's gone, or it would go back there if that did.
        (f["project"], f["heading"]) = (.null, .null)
        f["sortKey"] = .string(key(after: nil, in: snapshot.todos.filter { placementMatches($0, .area(home)) && $0.id != t.id }.map(\.sortKey), ids: []))
    }

    /// Adds to `f` the change to a to-do's reminder, if it has one, for a When of `day`.
    private func moveReminder(of t: Todo, to day: Day?, _ f: inout Fields) {
        guard let reminder = t.reminder else { return }
        guard let day else { f["reminder"] = .null; return }
        guard Day(reminder, calendar: calendar) != day else { return }
        let time = calendar.dateComponents([.hour, .minute, .second], from: reminder)
        if let at = calendar.date(bySettingHour: time.hour!, minute: time.minute!, second: time.second!, of: day.date(calendar: calendar)) {
            f["reminder"] = .string(ISO.string(at))
        }
    }

    public func setDeadline(_ id: UUID, _ day: Day?, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        var f: Fields = ["deadline": day.map { .string($0.description) } ?? .null]
        // It may have been all that kept it in Today.
        if t.focus, ![t.when, day].contains(where: { $0.map { $0 <= today } ?? false }) { f["focus"] = false }
        set(t.ref, f, undo: undo, action: "Change Deadline")
    }

    /// Moves to-dos to another list. Clears the old place so a to-do is only ever in one. Where it is and its date are
    /// separate: neither changes the other, but that a date takes one out of the Inbox, as in `setWhen`. A reminder follows
    /// a change of date.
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
            case .anytime: f = ["when": .null, "evening": false]
            // A list replaces the old one. The Inbox is no list.
            case .inbox: f = ["area": .null, "project": .null, "heading": .null]
            case .area(let a): f = ["area": .ref(a), "project": .null, "heading": .null]
            case .project(let p, let h): f = ["area": .null, "project": .ref(p), "heading": h.map { .ref($0) } ?? .null]
            }
            switch placement {
            case .area, .project, .inbox:
                let siblings = snapshot.todos.filter { placementMatches($0, placement) && $0.id != id }
                f["sortKey"] = .string(key(after: nil, in: siblings.map(\.sortKey), ids: []))
            case .today, .day, .anytime: fileInDefaultArea(t, &f)
            }
            switch placement {
            case .today: moveReminder(of: t, to: today, &f)
            case .day(let d): moveReminder(of: t, to: d, &f)
            case .anytime: moveReminder(of: t, to: nil, &f)
            case .area, .project, .inbox: break
            }
            // It was for the day it was on.
            switch placement {
            case .day(let d): if t.focus, d > today { f["focus"] = false }
            case .anytime, .today(evening: true): if t.focus { f["focus"] = false }
            default: break
            }
            set(t.ref, f, undo: undo)
        }
    }

    /// Reorders to-dos, keeping them in the order given, between two neighbours as shown on screen.
    /// - Parameters:
    ///   - today: reorder Today's (and Upcoming's) own order rather than the to-dos' list order.
    ///   - section: the rows of the section as shown, top to bottom. For `today`, rows there without a key of their
    ///     own (from Quick Entry, the CLI, a repeat or a deadline) get one first, in the order shown, so the moved
    ///     to-dos land where they were dropped. When nil, the section is found in Today or Upcoming, or is the list
    ///     the next to-do is in. Rows there that share their list key with the two neighbours (made on two devices
    ///     while apart, or by an agent with no key) get new ones, so there's room between them.
    public func reorder(_ ids: [UUID], after previous: UUID?, before next: UUID?, today: Bool, section: [UUID]? = nil,
                        undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Reorder") }
        if today { keyTodayOrder(section ?? daySection(containing: [previous, next].compactMap { $0 }), except: Set(ids), undo: undo) }
        let field = today ? "todayKey" : "sortKey"
        func k(_ id: UUID?) -> String? {
            guard let id, let t = snapshot.todo(id) else { return nil }
            return today ? t.todayKey : t.sortKey
        }
        // The rows from the next one down, whose keys may be in the way.
        var below = next.map { [(ref: RecordRef(.todo, $0), key: k($0) ?? "")] } ?? []
        if !today, let next = next.flatMap(snapshot.todo) {
            let rows = section?.compactMap(snapshot.todo) ?? snapshot.todos.filter { placementMatches($0, placement(of: next)) }
            below = rows.filter { !ids.contains($0.id) }.drop { $0.id != next.id }.map { ($0.ref, $0.sortKey) }
        }
        let moving = ids.compactMap(snapshot.todo).map(\.ref)
        for (ref, key) in keys(for: moving, after: k(previous), above: below) { set(ref, [field: .string(key)], undo: undo) }
    }

    /// Keys that put records after the key `lo` and above the rows `below`, top to bottom. The first of those share
    /// `lo` when two devices appended while apart, and then get keys too, so there's room.
    private func keys(for moving: [RecordRef], after lo: String?, above below: [(ref: RecordRef, key: String)]) -> [(RecordRef, String)] {
        let lo = lo ?? ""
        let tied = below.prefix { $0.key == lo }
        let refs = moving + tied.map(\.ref)
        let hi = below.dropFirst(tied.count).first.flatMap { $0.key > lo ? $0.key : nil }
        guard let keys = try? SortKey.keys(refs.count, after: lo.isEmpty ? nil : lo, before: hi) else { return [] }
        return Array(zip(refs, keys))
    }

    /// A key after everything in Today. To-dos there without one sort last, so they get theirs first, in the order
    /// shown; that moves nothing, so there's nothing to undo.
    private func endOfToday(except id: UUID? = nil) -> String {
        let todays = list(.today).allTodos.filter { $0.id != id }
        var last = todays.compactMap(\.todayKey).max()
        for t in todays where t.todayKey == nil {
            last = (try? SortKey.between(last, nil)) ?? "V"
            set(t.ref, ["todayKey": last.map { .string($0) } ?? .null])
        }
        return (try? SortKey.between(last, nil)) ?? "V"
    }

    /// The section of Today or Upcoming that holds any of these to-dos, as shown.
    private func daySection(containing ids: [UUID]) -> [UUID] {
        guard !ids.isEmpty else { return [] }
        for list in [list(.today), list(.upcoming)] {
            if let s = list.sections.first(where: { $0.todos.contains { ids.contains($0.id) } }) { return s.todos.map(\.id) }
        }
        return []
    }

    /// Makes Today's keys of a section's rows increase down the section as shown, writing only from the first row
    /// that breaks the order. Rows with no key sort after those with one, so usually only they get keys.
    private func keyTodayOrder(_ rows: [UUID], except moving: Set<UUID>, undo: UndoManager?) {
        let todos = rows.filter { !moving.contains($0) }.compactMap(snapshot.todo)
        var last: String?
        for (i, t) in todos.enumerated() {
            if let k = t.todayKey, !k.isEmpty, last.map({ k > $0 }) ?? true { last = k; continue }
            let rest = todos[i...]
            guard let keys = try? SortKey.keys(rest.count, after: last, before: nil) else { return }
            for (t, k) in zip(rest, keys) { set(t.ref, ["todayKey": .string(k)], undo: undo) }
            return
        }
    }

    /// Deletes a record to the Trash.
    public func delete(_ ref: RecordRef, undo: UndoManager? = nil) {
        setDeleted(true, [ref], undo: undo)
        undo?.setActionName("Delete")
    }

    /// Takes one record out of the Trash, and nothing deleted with it: see `putBack`.
    public func restore(_ ref: RecordRef, undo: UndoManager? = nil) {
        setDeleted(false, [ref], undo: undo)
    }

    /// Deletes or restores records in the order given, as one change. Undo and redo keep that order, which is how
    /// `putBack` knows what was deleted together. Skips those already so, or deleted for good since.
    private func setDeleted(_ deleted: Bool, _ refs: [RecordRef], undo: UndoManager?) {
        // An edit brings a deleted note back, so what's been typed goes first.
        if deleted { saveNotes() }
        let changing = refs.filter { ref in (try? store.record(ref)).map { $0.deleted != deleted && !$0.purged } ?? false }
        guard !changing.isEmpty, run({ for ref in changing { try store.perform(deleted ? .delete : .restore, on: ref) } }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.setDeleted(!deleted, changing, undo: undo) }
    }

    /// Put Back: takes things out of the Trash, given their ids. A project, area or folder comes back with what was deleted
    /// along with it, but not what had been deleted before it. A heading brings back its project, without which it
    /// would show nowhere. A to-do whose project is still in the Trash shows as in none until that's put back too.
    public func putBack(_ ids: [UUID], undo: UndoManager? = nil) {
        let trash = [RecordType.area, .project, .folder, .heading, .todo, .note].flatMap(trashedStates)
        var back: [RecordRef: HLC] = [:]
        func add(_ s: RecordState) {
            guard let deletion = s.clocks[Schema.deleted], back[s.ref] == nil else { return }
            let project = s.ref.type == .heading ? trash.first { s.refers(to: $0.ref) } : nil
            // Its project was deleted for good on another device: it stays here rather than nowhere.
            if s.ref.type == .heading, project == nil, !snapshot.projects.contains(where: { s.refers(to: $0.ref) }) { return }
            back[s.ref] = deletion
            if let project { add(project) }
            guard [.project, .area, .folder].contains(s.ref.type) else { return }
            // `deleteList` deletes the list, then what's in it, in one go: the same device's next deletions, up to a pause.
            // After one, something put back on its own was deleted again on its own.
            var last = deletion.millis
            let together = trash.compactMap { t in t.clocks[Schema.deleted].map { (state: t, clock: $0) } }
                .filter { $0.clock.node == deletion.node && $0.clock > deletion }.sorted { $0.clock < $1.clock }
                .prefix { t in
                    defer { last = t.clock.millis }
                    return t.clock.millis - last <= 2000
                }.map(\.state)
            let headings = together.filter { $0.ref.type == .heading && $0.refers(to: s.ref) }
            for inner in together where inner.refers(to: s.ref) || headings.contains(where: { inner.refers(to: $0.ref) }) { add(inner) }
        }
        for s in trash where ids.contains(s.ref.id) { add(s) }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Put Back") }
        // One that was taken away, and written in elsewhere since, is like any other from now on.
        let taken = trash.filter { back[$0.ref] != nil && $0.fields[Schema.discarded] == true }.map(\.ref)
        if !taken.isEmpty { _ = run { for ref in taken { try store.perform(.set([Schema.discarded: .null]), on: ref) } } }
        // In the order they were deleted, so undoing this deletes them in that order again.
        setDeleted(false, back.sorted { $0.value < $1.value }.map(\.key), undo: undo)
    }

    /// Deletes an area, project or folder with everything in it, to the Trash, as Things does: an area's projects and
    /// to-dos, a project's headings and to-dos, done ones included, and the folders and notes in any of them. One undo brings them all back, and so does putting
    /// the area or project back from the Trash, which needs each list deleted before what's in it.
    /// - Parameter keepingContents: only it goes. An area's to-dos and notes move to the Inbox, and its projects and folders stay,
    ///   in no area; what's in a folder moves to where the folder was. A project always goes whole.
    public func deleteList(_ ref: RecordRef, keepingContents: Bool = false, undo: UndoManager? = nil) {
        saveNotes()
        let s = snapshot
        if keepingContents, ref.type == .area {
            undo?.beginUndoGrouping()
            defer { undo?.endUndoGrouping(); undo?.setActionName("Delete Area") }
            let todos = s.todos.filter { $0.area == ref.id && s.projectID(of: $0) == nil }.map(\.id)
            move(todos, to: .inbox, undo: undo)
            moveNotes(s.notes.filter { $0.area == ref.id }.map(\.id), to: NotePlace(), undo: undo)
            for p in s.projects where p.area == ref.id { set(p.ref, ["area": .null], undo: undo) }
            for f in s.folders(in: NotePlace(area: ref.id)) { set(f.ref, NotePlace().fields, undo: undo) }
            return setDeleted(true, [ref], undo: undo)
        }
        if keepingContents, let folder = s.folder(ref.id) {
            undo?.beginUndoGrouping()
            defer { undo?.endUndoGrouping(); undo?.setActionName("Delete Folder") }
            moveNotes(s.notes.filter { $0.folder == ref.id }.map(\.id), to: folder.place, undo: undo)
            for f in s.folders(in: NotePlace(folder: ref.id)) { moveFolder(f.id, to: folder.place, undo: undo) }
            return setDeleted(true, [ref], undo: undo)
        }
        var refs = [ref]
        var projects: Set<UUID> = []
        // Each before what's in it: see `putBack`.
        var folders: [Folder] = [], notes: [Note] = []
        func add(foldersIn place: NotePlace) { folders += s.folderTree(in: place).map(\.folder) }
        switch ref.type {
        case .area:
            projects = Set(s.projects.filter { $0.area == ref.id }.map(\.id))
            refs += projects.map { RecordRef(.project, $0) }
            refs += s.todos.filter { $0.area == ref.id && s.projectID(of: $0) == nil }.map(\.ref)
            add(foldersIn: NotePlace(area: ref.id))
            notes = s.notes.filter { $0.area == ref.id }
        case .project:
            projects = [ref.id]
        case .folder:
            add(foldersIn: NotePlace(folder: ref.id))
            notes = s.notes.filter { $0.folder == ref.id }
        default:
            break
        }
        for p in projects { add(foldersIn: NotePlace(project: p)) }
        let inside = Set(folders.map(\.id))
        refs += folders.map(\.ref)
        refs += s.headings.filter { projects.contains($0.project) }.map(\.ref)
        refs += s.todos.filter { s.projectID(of: $0).map(projects.contains) ?? false }.map(\.ref)
        refs += (notes + s.notes.filter { $0.project.map(projects.contains) ?? $0.folder.map(inside.contains) ?? false }).map(\.ref)
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(ref.type == .area ? "Delete Area" : ref.type == .project ? "Delete Project" : ref.type == .folder ? "Delete Folder" : "Delete") }
        setDeleted(true, refs, undo: undo)
    }

    /// Deletes everything in the Trash for good: deleted to-dos, notes, projects, areas, folders and headings, on every device. It
    /// can't be undone, so it registers no undo; ask first.
    public func emptyTrash() {
        let refs = [RecordType.todo, .note, .heading, .folder, .project, .area].flatMap { trashedStates($0).map(\.ref) }
        deleteImmediately(refs)
    }

    /// How many things `emptyTrash()` would delete for good.
    /// Counted in SQL, without decoding records, since menus ask often.
    public var trashCount: Int {
        _ = loadedVersion
        return (try? store.db.read { db in
            let whole = "FROM view WHERE deleted = 1 AND type IN ('todo', 'note', 'heading', 'folder', 'project', 'area') AND json_extract(state, '$.clocks._purged') IS NULL"
            let kept = try Int.fetchOne(db, sql: "SELECT COUNT(*) \(whole) AND COALESCE(json_extract(state, '$.fields.discarded'), 0) != 1") ?? 0
            // Of those taken away, only the few that may have something in them are read.
            let taken = try String.fetchAll(db, sql: """
                SELECT state \(whole) AND json_extract(state, '$.fields.discarded') = 1
                AND (type = 'note' AND COALESCE(json_extract(state, '$.fields.title'), '') || COALESCE(json_extract(state, '$.fields.body'), '') != ''
                     OR (SELECT COUNT(DISTINCT value) FROM json_each(state, '$.clocks') WHERE key NOT IN ('_deleted', 'discarded')) > 1)
                """)
            return try kept + taken.count { try JSONDecoder().decode(RecordState.self, from: Data($0.utf8)).isInTrash }
        }) ?? 0
    }

    /// Delete Immediately: deletes things in the Trash for good, given their ids. A project takes its headings along,
    /// which could show nowhere without it; its to-dos stay in the Trash.
    public func deleteImmediately(ids: [UUID]) {
        let trash = [RecordType.todo, .note, .heading, .folder, .project, .area].flatMap(trashedStates)
        let projects = trash.filter { $0.ref.type == .project && ids.contains($0.ref.id) }
        deleteImmediately(trash.filter { s in
            ids.contains(s.ref.id) || s.ref.type == .heading && projects.contains { s.refers(to: $0.ref) }
        }.map(\.ref))
    }

    /// Deletes records in the Trash for good, on every device. Their content is gone at once and can't be brought
    /// back, so this registers no undo. Records that aren't in the Trash are left alone.
    public func deleteImmediately(_ refs: [RecordRef]) {
        let inTrash = refs.filter { ref in (try? store.record(ref)).map { $0.deleted && !$0.purged } ?? false }
        guard !inTrash.isEmpty else { return }
        _ = run { for ref in inTrash { try store.perform(.purge, on: ref) } }
        let notes = Set(inTrash.filter { $0.type == .note }.map(\.id))
        if !notes.isEmpty { forgetPurgedPlaces(); dropSuggestions(of: notes) }
    }

    /// Takes back something just made here, or a repeat's unused next copy, without it reaching the Trash. If someone else
    /// has changed it since, it goes to the Trash like anything else.
    public func takeBack(_ ref: RecordRef, undo: UndoManager? = nil) {
        guard let s = try? store.record(ref) else { return }
        if s.createdBy == store.actor ? isOnlyMine(s) : Self.untouched(s) { discard(ref, undo: undo) } else { setDeleted(true, [ref], undo: undo) }
    }

    /// Takes away something blank that was made here, unless someone else has changed it since.
    /// - Parameter unlessSent: and unless it was sent, when someone may be writing in it on a device that's offline.
    public func discardBlank(_ ref: RecordRef, unlessSent: Bool = false) {
        guard let s = try? store.record(ref), isOnlyMine(s), !unlessSent || isUnsent(ref) else { return }
        discard(ref)
    }

    /// Made here, and written by this device alone: `_deleted` still has the clock it was made with, or that of an undo here.
    private func isOnlyMine(_ s: RecordState) -> Bool {
        s.createdBy == store.actor && Set((s.writers.union([s.clocks[Schema.deleted]].compactMap(\.self))).map(\.node)).count <= 1
    }

    /// Whether a note's text is still `body`, without decoding the record: it's asked at every save while typing.
    func isStored(body: String, of ref: RecordRef) throws -> Bool {
        try store.db.read { db in
            try Bool.fetchOne(db, sql: "SELECT json_extract(state, '$.fields.body') = ? FROM view WHERE type = ? AND id = ?",
                              arguments: [body, ref.type.rawValue, ref.id.uuidString]) ?? false
        }
    }

    /// Whether the server can't have it yet, so nor can any other device.
    private func isUnsent(_ ref: RecordRef) -> Bool {
        let key: StatementArguments = [ref.type.rawValue, ref.id.uuidString]
        return (try? store.db.read { db in
            let known = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM snapshot WHERE type = ? AND id = ?)", arguments: key) ?? true
            return try !known && !(Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM outbox WHERE type = ? AND id = ? AND (sent = 1 OR acked_seq IS NOT NULL))", arguments: key) ?? true)
        }) ?? false
    }

    /// The server keeps a tombstone of every deletion, so the record is marked `discarded` first and the Trash skips it,
    /// unless it turns out that someone was writing in it: see `RecordState.isInTrash`.
    private func discard(_ ref: RecordRef, undo: UndoManager? = nil) {
        guard run({
            // An image or file has no such field, and is never in the Trash.
            if ref.type != .attachment { try store.perform(.set([Schema.discarded: true]), on: ref) }
            try store.perform(.delete, on: ref)
        }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.undiscard(ref, undo: undo) }
    }

    func takeAway(_ ref: RecordRef) { discard(ref) }

    private func undiscard(_ ref: RecordRef, undo: UndoManager?) {
        guard run({
            try store.perform(.restore, on: ref)
            if ref.type != .attachment { try store.perform(.set([Schema.discarded: .null]), on: ref) }
        }) else { return }
        undo?.registerUndo(withTarget: self) { lib in lib.takeBack(ref, undo: undo) }
    }

    /// Accepts an agent's suggested to-do onto my list, at the end, as the design says agents can't reorder my lists.
    public func accept(_ id: UUID, undo: UndoManager? = nil) {
        guard let t = snapshot.todo(id) else { return }
        let siblings = snapshot.todos.filter { $0.isOpen && $0.project == t.project && $0.area == t.area && $0.heading == t.heading }
        var f: Fields = ["state": "open", "sortKey": .string(key(after: nil, in: siblings.map(\.sortKey), ids: []))]
        if t.when.map({ $0 <= today }) ?? false {
            f["todayKey"] = .string(endOfToday())
        }
        // I've looked at it, and it has its date.
        if t.when != nil { fileInDefaultArea(t, &f) }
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

    /// Sets the tags of a to-do or a note.
    public func setTags(_ id: UUID, _ tags: [String], undo: UndoManager? = nil) {
        guard let ref = snapshot.todo(id)?.ref ?? snapshot.note(id)?.ref else { return }
        set(ref, ["tags": tags.isEmpty ? .null : .array(tags.map { .string($0) })], undo: undo, action: "Change Tags")
    }

    /// Adds tags to several notes or to-dos, or takes them away, as one step. "Work" and "work" are one.
    public func changeTags(_ ids: [UUID], _ tags: [String], adding: Bool, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Change Tags") }
        for id in ids {
            guard let old = snapshot.todo(id)?.tags ?? snapshot.note(id)?.tags else { continue }
            func has(_ all: [String], _ tag: String) -> Bool { all.contains { $0.caseInsensitiveCompare(tag) == .orderedSame } }
            let new = adding ? old + tags.filter { !has(old, $0) } : old.filter { !has(tags, $0) }
            if new != old { setTags(id, new, undo: undo) }
        }
    }

    /// Every tag in use, on to-dos and notes, for completion.
    public var allTags: [String] { Array(Set(snapshot.todos.flatMap(\.tags) + snapshot.notes.flatMap(\.tags))).sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending } }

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
        f.merge(homeFields(for: .project, f)) { _, new in new }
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

    /// The project's open to-dos, which completing it would have to deal with.
    public func openTodos(inProject id: UUID) -> [Todo] {
        snapshot.todos.filter { snapshot.projectID(of: $0) == id && $0.isOpen }
    }

    /// Marks a project completed, and its open to-dos completed with it, or canceled with `cancelRemaining`, as
    /// Things asks. Repeating to-dos in it make no next copy: the project is finished.
    public func completeProject(_ id: UUID, cancelRemaining: Bool = false, undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Complete Project") }
        for t in openTodos(inProject: id) { complete(t.id, canceled: cancelRemaining, repeats: false, undo: undo) }
        set(RecordRef(.project, id), ["status": "completed"], undo: undo)
    }

    /// Moves an area or project to a place among the others shown with it: `slot` counts those above it.
    public func reorderRecord(_ ref: RecordRef, to slot: Int, among others: [(ref: RecordRef, key: String)], undo: UndoManager? = nil) {
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName("Reorder") }
        for (ref, key) in keys(for: [ref], after: slot > 0 ? others[slot - 1].key : nil, above: Array(others[slot...])) {
            set(ref, ["sortKey": .string(key)], undo: undo)
        }
    }

    // MARK: Internals

    @discardableResult
    func create(_ type: RecordType, _ fields: Fields, undo: UndoManager?, action: String, sends: Bool = true) -> UUID? {
        let ref = RecordRef(type, .v7())
        guard run(sends: sends, { _ = try store.perform(.create(fields), on: ref) }) else { return nil }
        registerCreation(ref, undo: undo, action: action)
        return ref.id
    }

    /// Undoing a creation takes the record back rather than sending it to the Trash.
    private func registerCreation(_ ref: RecordRef, undo: UndoManager?, action: String) {
        undo?.registerUndo(withTarget: self) { lib in lib.takeBack(ref, undo: undo) }
        undo?.setActionName(action)
    }

    /// - Parameter sends: false leaves telling sync to the caller, as while typing in a note.
    func run(sends: Bool = true, _ body: () throws -> Void) -> Bool {
        do {
            try body()
            reload()
            if sends { onLocalChange() }
            return true
        } catch {
            reload()
            report("That change couldn't be made (\(error)).")
            return false
        }
    }

    private func report(_ message: String) {
        if let sink = errorSinks.last { sink(message) } else { lastError = message }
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

    /// The list a to-do is in, as a placement for another like it.
    func placement(of t: Todo) -> TodoPlacement {
        if let h = t.heading, let p = snapshot.heading(h)?.project { return .project(p, heading: h) }
        if let p = t.project { return .project(p) }
        if let a = t.area { return .area(a) }
        return .inbox
    }

    // MARK: Repeating to-dos

    /// The id of a repeating to-do's next copy: derived from the to-do and the copy's occurrence, so devices that
    /// complete the same instance while apart make the same record, which sync turns into one. nil when the rule
    /// can't be read.
    nonisolated static func nextCopyID(of t: Todo) -> UUID? {
        guard let raw = t.repeatRule, let rule = RepeatRule(raw) else { return nil }
        return .derived(from: t.id, "repeat/\(rule.occurrence + 1)")
    }

    /// The record of a to-do's next copy, made or not. A copy deleted for good keeps its id forever; the next one takes
    /// an id derived from it, the same everywhere.
    private func nextCopyRef(of t: Todo) -> RecordRef? {
        guard var id = Self.nextCopyID(of: t) else { return nil }
        while let s = try? store.record(RecordRef(.todo, id)), s.purged { id = .derived(from: id, "after-purge") }
        return RecordRef(.todo, id)
    }

    /// A record nobody has changed since it was made: every field was written by the one op that made it. Undoing and
    /// redoing that writes `discarded` again, which isn't a change to it.
    nonisolated static func untouched(_ s: RecordState) -> Bool {
        s.writers.count <= 1
    }

    /// Makes a repeating to-do's next copy, unless it exists already (made by another device, or kept after being
    /// edited). One discarded when the original was reopened comes back, with every field written afresh.
    private func makeNextCopy(of t: Todo, undo: UndoManager?) {
        guard let ref = nextCopyRef(of: t), var fields = Self.nextRepeat(of: t, copy: ref.id, completedOn: today, calendar: calendar) else { return }
        guard let existing = try? store.record(ref) else {
            if createTodo(ref, t.title, at: placement(of: t), after: t.id, fields: fields) != nil {
                registerCreation(ref, undo: undo, action: "Complete To-Do")
            }
            return
        }
        guard existing.deleted else { return }
        // Write every field the record has ever had, so it reads as untouched again.
        fields["title"] = .string(t.title)
        fields["state"] = "open"
        switch placement(of: t) {
        case .project(let p, let h): fields["project"] = .ref(p); fields["heading"] = h.map { .ref($0) } ?? .null
        case .area(let a): fields["area"] = .ref(a)
        default: break
        }
        let siblings = snapshot.todos.filter { placementMatches($0, placement(of: t)) }
        fields["sortKey"] = .string(key(after: t.id, in: siblings.map(\.sortKey), ids: siblings.map(\.id)))
        for key in existing.clocks.keys where key != Schema.deleted && fields[key] == nil { fields[key] = .null }
        guard run({
            try store.perform(.restore, on: ref)
            try store.perform(.set(fields), on: ref)
        }) else { return }
        registerCreation(ref, undo: undo, action: "Complete To-Do")
    }

    /// The fields of a repeating to-do's next copy, or nil when the rule has ended.
    nonisolated static func nextRepeat(of t: Todo, copy: UUID, completedOn today: Day, calendar: Calendar) -> Fields? {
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
        if !t.checklist.isEmpty {
            // Derived ids, like the copy's own, so both devices' copies are the same.
            f["checklist"] = ChecklistItem.value(t.checklist.enumerated().map { i, item in
                ChecklistItem(id: .derived(from: copy, "checklist/\(i)"), title: item.title)
            })
        }
        if t.evening { f["evening"] = true }
        if let priority = t.priority { f["priority"] = .string(priority.rawValue) }
        return f
    }
}

extension RecordState {
    /// The clocks that last wrote its fields, but for whether it's deleted or taken away.
    var writers: Set<HLC> { Set(clocks.filter { $0.key != Schema.deleted && $0.key != Schema.discarded }.values) }

    /// Whether the Trash shows it. Not when it was purged, nor when it was taken away unused; but one taken away on one device
    /// while words or changes were on their way from another does, or they'd be nowhere.
    var isInTrash: Bool {
        guard deleted, !purged else { return false }
        guard fields[Schema.discarded] == true else { return true }
        // Nobody had added it.
        if fields["state"]?.string == TodoState.suggested.rawValue { return false }
        if ref.type == .note, ["title", Schema.body].contains(where: { !(fields[$0]?.string ?? "").allSatisfy(\.isWhitespace) }) { return true }
        let node = clocks[Schema.discarded]?.node
        return writers.count > 1 && writers.contains { $0.node != node }
    }
}

private extension RecordState {
    /// Whether this names a project, heading, folder or area as the one it's in.
    func refers(to list: RecordRef) -> Bool {
        switch list.type {
        case .project, .heading, .folder, .area: fields[list.type.rawValue]?.string.flatMap(UUID.init(uuidString:)) == list.id
        default: false
        }
    }
}

/// A When choice from the picker or Quick Entry.
public enum WhenChoice: Hashable, Sendable {
    case day(Day, evening: Bool = false)
    /// Start Anytime: no date, and out of the Inbox.
    case anytime
}
