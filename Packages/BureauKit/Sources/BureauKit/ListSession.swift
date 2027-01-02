import BureauCore
import Foundation
import Observation

/// One window's (or one iPhone screen's) view of the library: the list shown, the done to-dos it keeps in place for
/// now, its own errors, and the commands that act on to-dos in a list, with Things' rules for each. Several sessions
/// share one `Library` without disturbing each other. The Mac's `WindowModel` and the iPhone's screens are the UI
/// glue around one of these.
///
/// **Completed rows.** A to-do checked while its list is shown stays there, checked, so it doesn't vanish under the
/// pointer and can be unchecked. When they go depends on `logMode`, Things' "Move completed items to Logbook" setting:
/// - `.immediately` (the default): once `logDelay` passes with no further checks (so a run of checks goes together),
///   when the list is left, and at midnight.
/// - `.daily`: everything completed today stays, in every list, until midnight.
/// - `.manually`: until `logCompleted()` (Items › Log Completed).
/// A row checked on another device while the list is shown stays just the same. Kept rows are those completed at or after `completedSince`, so nothing has to route checks
/// through here: a checkbox that calls `Library.toggleDone` directly is kept just the same.
///
/// Every log moves `Library.loggedThrough` on. Under Daily and Manually a session never keeps rows completed before
/// it, so Log Completed in one window clears the others, and a relaunch brings back only what was still kept.
@MainActor
@Observable
public final class ListSession {
    public let library: Library
    @ObservationIgnored public weak var undo: UndoManager?

    public var list: ListID {
        didSet {
            guard list != oldValue else { return }
            showsRest = false
            if logMode == .immediately { logCompleted() }
        }
    }

    /// Things' "Move completed items to Logbook" setting: when done rows leave the lists for the Logbook.
    public enum LogMode: String, CaseIterable, Sendable {
        case immediately, daily, manually
    }

    /// When done rows go. Daily brings back what was completed earlier today and not yet logged, as it stays until
    /// midnight; Manually brings back what was completed since the last log; Immediately starts the wait for rows kept
    /// by the other modes. Set it after `Library.logbookDefaults`, so a relaunch keeps what was kept.
    public var logMode: LogMode = .immediately {
        didSet {
            guard logMode != oldValue else { return }
            logTask?.cancel()
            logTask = nil
            keptRows = []
            let midnight = library.calendar.startOfDay(for: library.now())
            switch logMode {
            case .immediately: break
            case .daily:
                // Everything completed today, less what has been logged since midnight.
                if library.loggedThrough == nil { library.loggedThrough = midnight }
                completedSince = min(completedSince, max(midnight, library.loggedThrough ?? midnight))
            case .manually:
                // Everything completed since the last log anywhere. With nothing logged yet, what was done before this
                // session began counts as logged, here and after a relaunch.
                if library.loggedThrough == nil { library.loggedThrough = completedSince }
                completedSince = min(completedSince, library.loggedThrough ?? completedSince)
            }
            libraryChanged()
        }
    }
    /// Things' "Group to-dos in the Today list by project or area" setting. It changes only how Today is shown: the
    /// order underneath is the same `todayKey` either way, so turning it off brings back the order from before.
    public var groupsToday = false
    /// Whether Today shows what isn't in Focus, or the Logbook all that agents finished. Folded again on leaving it, and every
    /// morning. See `folded`.
    public var showsRest = false
    /// Which of the list's to-dos the window shows, when it filters them (Today by tag, a project's later ones hidden).
    /// Dropping and moving count only these.
    @ObservationIgnored public var shows: (Todo) -> Bool = { _ in true }
    /// Done to-dos completed at or after this stay where they were. Moves on as rows are logged.
    public private(set) var completedSince: Date
    /// The last change made here that couldn't be made, for this window's alert. Never contains content.
    public var lastError: String?
    /// How long checked rows stay after the last check, in `.immediately` mode: about what Things waits.
    @ObservationIgnored public var logDelay: Duration = .milliseconds(1500)

    /// Runs a change this session makes on its own, such as done rows leaving for the Logbook, so the app can
    /// animate it. By default the change just runs.
    @ObservationIgnored public var animating: @MainActor (() -> Void) -> Void = { $0() }

    @ObservationIgnored private var logTask: Task<Void, Never>?
    /// The kept rows the pending log was armed for.
    @ObservationIgnored private var keptRows: Set<UUID> = []
    @ObservationIgnored private var shownDay: Day

    public init(library: Library, list: ListID = .today) {
        self.library = library
        self.list = list
        completedSince = .distantFuture
        shownDay = library.today
        log(advancingLibrary: false)
        watch()
    }


    /// The list as shown, with done rows kept.
    public var content: ListContent {
        list == .trash ? library.trash() : library.list(list, completedSince: completedSince, groupsToday: groupsToday)
    }

    /// `content`, or what a window makes of it, as it's shown: in Today Focus, then the rest in one line until that's opened, and
    /// likewise the last few that agents finished in the Logbook. Only for showing: where things go depends on the whole list.
    public func folded(_ content: ListContent, keeping shown: UUID? = nil) -> ListContent {
        switch list {
        case .today: content.foldingRest(isOpen: showsRest, keeping: shown, today: library.today)
        case .logbook: content.foldingFinishedByAgents(isOpen: showsRest, keeping: shown)
        default: content
        }
    }

    /// Brings out what's folded away when one of these is in it: what was just put there is never out of sight.
    public func reveal(_ ids: [UUID]) {
        let shown = Set(folded(content).allTodos.map(\.id))
        if content.allTodos.contains(where: { ids.contains($0.id) && !shown.contains($0.id) }) { showsRest = true }
    }

    /// Logs the done rows now: they leave the list for the Logbook, in every window that keeps them.
    public func logCompleted() { log(advancingLibrary: true) }

    private func log(advancingLibrary: Bool) {
        logTask?.cancel()
        logTask = nil
        keptRows = []
        // completedAt has whole seconds. Start after every completion so far, and from the next whole second. One ahead
        // of the time here, from a device with a fast clock, waits: starting after it would log what's checked next.
        var since = Date(timeIntervalSince1970: (library.now().timeIntervalSince1970).rounded(.down))
        let now = library.now()
        if let latest = library.snapshot.todos.compactMap({ $0.isDone ? $0.completedAt : nil }).filter({ $0 <= now }).max(), latest >= since {
            since = latest.addingTimeInterval(1)
        }
        completedSince = since
        if advancingLibrary, library.loggedThrough.map({ $0 < since }) ?? true {
            library.loggedThrough = since
        }
    }

    /// Re-arms after every change to the library, to log kept rows `logDelay` after the latest check (Immediately), and
    /// at midnight (Immediately and Daily).
    private func watch() {
        withObservationTracking {
            _ = library.snapshot
            _ = library.today
            _ = library.loggedThrough
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.libraryChanged()
                self?.watch()
            }
        }
    }

    private func libraryChanged() {
        if library.today != shownDay {
            shownDay = library.today
            if showsRest { animating { showsRest = false } }
            if logMode != .manually {
                logCompleted()
                return
            }
        }
        if logMode != .immediately, let logged = library.loggedThrough, logged > completedSince {
            completedSince = logged   // logged in another window
        }
        guard logMode == .immediately else { return }
        // What an agent finishes doesn't stay in Today, so it mustn't make mine wait.
        let kept = Set(library.snapshot.todos.filter { t in
            t.isDone && !(list == .today && t.isFinishedByAgent) && (t.completedAt.map { $0 >= completedSince } ?? false)
        }.map(\.id))
        guard !kept.isEmpty else {
            logTask?.cancel()
            logTask = nil
            keptRows = []
            return
        }
        // Wait again from each new check, so a run of checks is logged together.
        guard !kept.isSubset(of: keptRows) || logTask == nil else { return }
        keptRows = kept
        logTask?.cancel()
        let delay = logDelay
        logTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.animating { self.logCompleted() }
        }
    }

    /// Runs library changes with their errors sent to this session.
    @discardableResult
    public func perform<T>(_ body: () -> T) -> T {
        library.reportingErrors(to: { [weak self] in self?.lastError = $0 }, body)
    }

    private func group(_ action: String, _ body: () -> Void) {
        undo?.beginUndoGrouping()
        perform(body)
        undo?.endUndoGrouping()
        undo?.setActionName(action)
    }

    // MARK: Where things go

    /// Where a new to-do goes in the list shown, and the section it shows in: Today gives it today, a project gives it
    /// that project, Anytime takes it out of the Inbox. nil where nothing can be made (Logbook, Trash).
    public var defaultPlacement: (placement: TodoPlacement, section: ListSection.Kind)? {
        switch list {
        case .inbox: (.inbox, .plain)
        case .today: (.today(evening: false), .plain)
        case .upcoming:
            { let d = library.today.adding(days: 1, calendar: library.calendar); return (.day(d), .day(d)) }()
        case .anytime: (.anytime, .plain)
        case .area(let a), .areaTodos(let a): (.area(a), .plain)
        case .project(let p): (.project(p), .plain)
        // Deadlines and Repeating gather to-dos by a field a new one wouldn't have; All Projects lists projects.
        case .logbook, .trash, .allProjects, .deadlines, .repeating, .notes, .handwritten, .journal, .areaNotes, .areaBlog, .folder: nil
        }
    }

    /// Where a to-do made just below `t` goes, so it joins the same group: This Evening, the same heading, the same
    /// day, or in a grouped Today the same project or area (`add` dates it today).
    public func placement(beside t: Todo) -> (placement: TodoPlacement, section: ListSection.Kind) {
        let s = library.snapshot
        let shown = content
        let sectionKind = shown.sections.first { $0.todos.contains { $0.id == t.id } }?.kind
        switch list {
        case .today:
            if t.focus { return (.today(evening: false), .focus) }
            if t.evening { return (.today(evening: true), .evening) }
            guard groupsToday else { return (.today(evening: false), .plain) }
            switch s.todayGroup(of: t) {
            case .project(let p): return (.project(p, heading: s.heading(t.heading).flatMap { $0.archived ? nil : $0.id }), .project(p))
            case .area(let a): return (.area(a), .area(a))
            default: return (.today(evening: false), .plain)
            }
        case .upcoming:
            if let w = t.when, let sectionKind { return (.day(w), sectionKind) }
        case .project(let p):
            if let w = t.when, w > library.today { return (.day(w), sectionKind ?? .plain) }
            return (.project(p, heading: t.heading), t.heading.map { .heading($0) } ?? .plain)
        default: break
        }
        if let h = t.heading, let p = s.heading(h)?.project { return (.project(p, heading: h), sectionKind ?? .plain) }
        if let p = t.project { return (.project(p), sectionKind ?? .plain) }
        if let a = t.area { return (.area(a), sectionKind ?? .plain) }
        // Anytime has nothing from the Inbox, so there one goes to the default area.
        return (list == .anytime ? .anytime : .inbox, sectionKind ?? .plain)
    }

    /// Where to-dos that exist already go when pasted or moved to a new to-do's `placement`. In a grouped Today they
    /// come into Today and keep their own project or area, as when dropped there.
    public func placementForExisting(_ placement: TodoPlacement) -> TodoPlacement {
        guard list == .today else { return placement }
        switch placement {
        case .project, .area: return .today(evening: false)
        default: return placement
        }
    }

    /// The section a to-do shows in.
    public func section(of id: UUID) -> ListSection.Kind? {
        content.sections.first { $0.todos.contains { $0.id == id } }?.kind
    }

    /// The list a to-do lives in, to show it there (search's Return).
    public func home(of id: UUID) -> ListID? {
        let s = library.snapshot
        guard let t = s.todo(id) else { return nil }
        if t.isDone { return .logbook }
        if let p = s.projectID(of: t) { return .project(p) }
        if let a = t.area { return .area(a) }
        return .inbox
    }

    // MARK: Making to-dos

    /// Makes a to-do per title, in order, below `after` (or at the end of `section`), as one undo step. A day also
    /// gives the to-do that date.
    @discardableResult
    public func add(_ titles: [String], at placement: TodoPlacement, after: UUID? = nil, section: ListSection.Kind,
                    notes: String = "") -> [UUID] {
        var ids: [UUID] = []
        group(titles.count == 1 ? "New To-Do" : "New To-Dos") {
            var after = after
            // A grouped Today's new loose to-do goes below the others, even ones with no Today key yet.
            var above = after ?? (groupsByList(section) ? rows(of: section).last : nil)
            let nextInSection = after.flatMap { a in
                content.sections.first { $0.kind == section }.flatMap { s in
                    s.todos.firstIndex { $0.id == a }.flatMap { i in i + 1 < s.todos.count ? s.todos[i + 1].id : nil }
                }
            }
            // A date inside a project keeps the project, as in Things, and the heading of the to-do above.
            var place = placement
            var extra: Fields = notes.isEmpty ? [:] : ["notes": .string(notes)]
            if case .project(let p) = list {
                let heading = after.flatMap(library.snapshot.todo)?.heading
                switch placement {
                case .day(let d): place = .project(p, heading: heading); extra["when"] = .string(d.description)
                default: break
                }
            }
            // In a grouped Today a new to-do can join a project or area; it's for today all the same.
            if list == .today {
                switch placement {
                case .project, .area: extra["when"] = .string(library.today.description)
                default: break
                }
                if section == .focus { extra["focus"] = true }
            }
            for title in titles {
                guard let id = library.addTodo(title, at: place, after: after, fields: extra, undo: undo) else { continue }
                // Today keeps its own order; put the new to-do where it was typed rather than at the end.
                if above != nil, list.ordersByDay {
                    reorder([id], after: above, before: nextInSection, in: section)
                }
                ids.append(id)
                after = id
                above = id
            }
        }
        return ids
    }

    /// Copies to-dos just below each, in the same list and group, as Duplicate To-Do does. Returns the copies.
    @discardableResult
    public func duplicate(_ ids: [UUID]) -> [UUID] {
        let todos = ids.compactMap(library.snapshot.todo)
        var made: [UUID] = []
        group("Duplicate") {
            for t in todos {
                let copy = UUID.v7()
                let kind = section(of: t.id), below = next(after: t.id)
                var f: Fields = ["when": t.whenValue]
                if !t.notes.isEmpty { f["notes"] = .string(t.notes) }
                if !t.tags.isEmpty { f["tags"] = .array(t.tags.map { .string($0) }) }
                if !t.checklist.isEmpty {
                    f["checklist"] = ChecklistItem.value(t.checklist.enumerated().map { i, item in
                        ChecklistItem(id: .derived(from: copy, "checklist/\(i)"), title: item.title, done: item.done)
                    })
                }
                if t.evening { f["evening"] = true }
                if t.focus { f["focus"] = true }
                if let r = t.reminder { f["reminder"] = .string(ISO.string(r)) }
                if let d = t.deadline { f["deadline"] = .string(d.description) }
                if let r = t.repeatRule { f["repeat"] = r }
                if let k = t.todayKey { f["todayKey"] = .string(k) }
                guard let id = library.addTodo(t.title, at: library.placement(of: t), after: t.id, fields: f, undo: undo) else { continue }
                if list.ordersByDay, let kind {
                    reorder([id], after: t.id, before: below, in: kind)
                }
                made.append(id)
            }
        }
        reveal(made)
        return made
    }

    /// Moves to-dos that exist already to a new to-do's `placement`, just below `after` in the list shown, or at the
    /// end: Paste and Move Here.
    public func place(_ ids: [UUID], at placement: TodoPlacement, after: UUID?) {
        let kind = after.flatMap(section(of:))
        // The neighbours that aren't moving themselves.
        let shown = kind.map(rows(of:)) ?? []
        let cut = after.flatMap(shown.firstIndex(of:)).map { $0 + 1 } ?? shown.count
        let above = shown[..<cut].last { !ids.contains($0) }, below = shown[cut...].first { !ids.contains($0) }
        group("Move") {
            // A date inside a project is that project's, as in `add`.
            if case .project(let p) = list {
                switch placement {
                case .day: library.move(ids, to: .project(p, heading: after.flatMap(library.snapshot.todo)?.heading), undo: undo)
                default: break
                }
            }
            library.move(ids, to: placementForExisting(placement), undo: undo)
            if list == .today, let kind { library.setFocus(ids, kind == .focus, undo: undo) }
            if let kind, above != nil || below != nil { reorder(ids, after: above, before: below, in: kind) }
        }
        reveal(ids)
    }

    // MARK: Changing to-dos

    /// ⌘K completes to-dos, or reopens them when every one is already done. ⌥⌘K cancels them, completed ones too, or
    /// reopens them when every one is already canceled.
    public func complete(_ ids: [UUID], canceled: Bool = false) {
        let todos = ids.compactMap(library.snapshot.todo)
        guard !todos.isEmpty else { return }
        let reopen = todos.allSatisfy { canceled ? $0.state == .canceled : $0.isDone }
        group(reopen ? "Reopen" : canceled ? "Cancel" : "Complete") {
            for t in todos {
                if reopen { library.reopen(t.id, undo: undo) }
                // Still done when it was, and a repeating one has made its next copy.
                else if canceled, t.state == .completed {
                    library.set(t.ref, ["state": "canceled", "completedBy": .string(library.store.actor.description)], undo: undo)
                }
                else if !t.isDone { library.complete(t.id, canceled: canceled, undo: undo) }
            }
        }
    }

    public func toggleDone(_ id: UUID) {
        perform { library.toggleDone(id, undo: undo) }
    }

    public func delete(_ ids: [UUID]) {
        group("Delete") {
            for id in ids { library.delete(RecordRef(.todo, id), undo: undo) }
        }
    }

    /// Moves to-dos one place up or down within their section (⌘↑, ⌘↓).
    public func move(_ ids: [UUID], up: Bool) {
        let ids = ids.filter { library.snapshot.todo($0).map(shows) ?? false }
        guard !ids.isEmpty, canReorder, let kind = section(of: ids[0]),
              let s = content.sections.first(where: { $0.kind == kind }) else { return }
        let rows = s.todos.filter(shows)
        guard let first = rows.firstIndex(where: { $0.id == ids[0] }) else { return }
        let others = rows.filter { !ids.contains($0.id) }
        // Where the block sits among the others now.
        let slot = rows[..<first].filter { !ids.contains($0.id) }.count
        let target = up ? slot - 1 : slot + 1
        guard target >= 0, target <= others.count else { return }
        let (after, before) = neighbours(at: target, among: others, in: s, moving: ids)
        let moving = ids.filter { id in s.todos.contains { $0.id == id } }
        group("Reorder") {
            regroup(moving.compactMap(library.snapshot.todo), into: kind, after: after, before: before)
            reorder(moving, after: after, before: before, in: kind)
        }
    }

    /// Whether to-dos in this list can be dragged into an order.
    public var canReorder: Bool {
        switch list {
        // Deadlines and Repeating are in date order.
        case .logbook, .trash, .allProjects, .deadlines, .repeating: false
        default: true
        }
    }

    // MARK: Drag and drop

    /// To-dos dropped into a section at `index` (counted among the section's rows as shown). Changing section changes
    /// what it means: This Evening sets evening, a heading moves into it, an Upcoming day or month reschedules.
    ///
    /// A grouped Today is the exception: its groups only show where to-dos belong, so a drop there never changes a
    /// to-do's project or area. One dropped on another group stays in its own; from This Evening or another list it
    /// comes into Today, in its own group.
    @discardableResult
    public func drop(_ ids: [UUID], into kind: ListSection.Kind, at index: Int?) -> Bool {
        guard canReorder, !ids.isEmpty, let section = content.sections.first(where: { $0.kind == kind }) else { return false }
        var moving = ids.compactMap(library.snapshot.todo)
        var arriving: [Todo] = []
        if groupsByList(kind) {
            let s = library.snapshot
            let shown = Set(dayRows)
            arriving = moving.filter { s.todayGroup(of: $0) != kind && !shown.contains($0.id) }
            moving = moving.filter { s.todayGroup(of: $0) == kind }
            // Dropped back where they were: write nothing, since the ungrouped order could change.
            let was = section.todos.filter(shows).map(\.id), mine = moving.map(\.id)
            let cut = min(index ?? was.count, was.count)
            if was[..<cut].filter({ !mine.contains($0) }) + mine + was[cut...].filter({ !mine.contains($0) }) == was { moving = [] }
        }
        guard !moving.isEmpty || !arriving.isEmpty else { return false }
        let rows = section.todos.filter(shows)
        let above = rows.prefix(index ?? rows.count).filter { !ids.contains($0.id) }.count
        let (after, before) = neighbours(at: above, among: rows.filter { !ids.contains($0.id) }, in: section, moving: ids)
        group("Move") {
            regroup(moving + arriving, into: kind, after: after, before: before)
            if !moving.isEmpty { reorder(moving.map(\.id), after: after, before: before, in: kind) }
        }
        return true
    }

    /// To-dos dropped on the line for the rest of Today leave Focus, for This Evening if that's when they are. Others come into Today.
    public func takeOutOfFocus(_ ids: [UUID]) {
        let todos = ids.compactMap(library.snapshot.todo)
        guard list == .today, !todos.isEmpty else { return }
        group("Move") {
            let tonight = todos.filter { $0.focus && $0.evening }
            library.setFocus(tonight.map(\.id), false, undo: undo)
            regroup(todos.filter { !($0.focus && $0.evening) }, into: .plain, after: nil, before: nil)
        }
    }

    /// The section's rows on either side of a place among the shown ones: just below the shown row above it, or just
    /// above the first shown row, whatever is hidden there.
    private func neighbours(at place: Int, among shown: [Todo], in section: ListSection, moving: [UUID]) -> (after: UUID?, before: UUID?) {
        let all = section.todos.map(\.id).filter { !moving.contains($0) }
        let i = if place > 0 { all.firstIndex(of: shown[place - 1].id)! + 1 }
            else { shown.first.flatMap { all.firstIndex(of: $0.id) } ?? all.count }
        return (i > 0 ? all[i - 1] : nil, i < all.count ? all[i] : nil)
    }

    /// Changes what has to change for to-dos to belong in a section of this list.
    private func regroup(_ todos: [Todo], into kind: ListSection.Kind, after: UUID?, before: UUID?) {
        let s = library.snapshot
        let today = library.today
        switch (list, kind) {
        case (.today, .focus):
            library.setFocus(todos.map(\.id), true, undo: undo)
        case (.today, .evening):
            library.setFocus(todos.map(\.id), false, undo: undo)
            let ids = todos.filter { !$0.evening || ($0.when.map { $0 > today } ?? true) }.map(\.id)
            if !ids.isEmpty { library.setWhen(ids, .day(today, evening: true), undo: undo) }
        case (.today, _):
            library.setFocus(todos.map(\.id), false, undo: undo)
            // Its groups by project or area only want to-dos to be in Today: see `drop`.
            // One that's there because it needs me keeps its date, or its having none.
            let ids = todos.filter { $0.evening || !$0.needsMe && ($0.when.map { $0 > today } ?? true) }.map(\.id)
            if !ids.isEmpty { library.setWhen(ids, .day(today), undo: undo) }
        case (.project(let p), ListSection.projectUpcoming):
            // Takes the date of the to-do it lands beside.
            moveInto(project: p, heading: nil, todos.map(\.id))
            if let day = (after ?? before).flatMap({ s.todo($0) }).flatMap({ s.upcomingDay($0, today: today) }) {
                let ids = todos.filter { $0.when != day }.map(\.id)
                if !ids.isEmpty { library.setWhen(ids, .day(day), undo: undo) }
            }
        case (.project(let p), .heading(let h)):
            moveInto(project: p, heading: h, todos.map(\.id))
            activate(todos)
        case (.project(let p), .plain):
            moveInto(project: p, heading: nil, todos.map(\.id))
            activate(todos)
        case (.upcoming, .day(let d)):
            let ids = todos.filter { $0.when != d }.map(\.id)
            if !ids.isEmpty { library.setWhen(ids, .day(d), undo: undo) }
        case (.upcoming, .later):
            // A month holds several days: take the day of the to-do it lands beside.
            if let day = (after ?? before).flatMap({ s.todo($0) }).flatMap({ s.upcomingDay($0, today: today) }) {
                let ids = todos.filter { $0.when != day }.map(\.id)
                if !ids.isEmpty { library.setWhen(ids, .day(day), undo: undo) }
            }
        case (.areaTodos, .project(let p)):
            // Shown in the order of its headings, so it goes under the one it lands in.
            moveInto(project: p, heading: (after ?? before).flatMap { s.todo($0) }.flatMap { s.projectID(of: $0) == p ? $0.heading : nil }, todos.map(\.id))
        case (_, .project(let p)):
            let ids = todos.filter { s.projectID(of: $0) != p }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .project(p), undo: undo) }
        case (.areaTodos(let a), .plain):
            let ids = todos.filter { $0.area != a || $0.project != nil || $0.heading != nil }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .area(a), undo: undo) }
        case (_, .area(let a)):
            let ids = todos.filter { $0.area != a || $0.project != nil || $0.heading != nil }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .area(a), undo: undo) }
        default:
            break
        }
    }

    /// Puts to-dos in a project (under a heading, or none) if they aren't there already.
    private func moveInto(project p: UUID, heading h: UUID?, _ ids: [UUID]) {
        let s = library.snapshot
        let moving = ids.compactMap(s.todo).filter { s.projectID(of: $0) != p || $0.heading != h }.map(\.id)
        if !moving.isEmpty { library.move(moving, to: .project(p, heading: h), undo: undo) }
    }

    /// Dropped among a project's active to-dos: no longer for later.
    private func activate(_ todos: [Todo]) {
        let ids = todos.filter { $0.when.map { $0 > library.today } ?? false }.map(\.id)
        if !ids.isEmpty { library.setWhen(ids, nil, undo: undo) }
    }

    /// To-dos dropped on a sidebar list: Today schedules them, a project or area takes them, the Inbox takes them out of theirs,
    /// the Logbook completes them, the Trash deletes them.
    @discardableResult
    public func drop(_ ids: [UUID], onSidebar target: ListID) -> Bool {
        let todos = ids.compactMap(library.snapshot.todo)
        guard !todos.isEmpty, !target.isNotes else { return false }
        let ids = todos.map(\.id)
        perform {
            switch target {
            case .inbox: library.move(ids, to: .inbox, undo: undo)
            case .today: library.setWhen(ids, .day(library.today), undo: undo)
            case .upcoming: library.setWhen(ids, .day(library.today.adding(days: 1, calendar: library.calendar)), undo: undo)
            case .anytime: library.setWhen(ids, .anytime, undo: undo)
            case .logbook: group("Complete") { for t in todos where t.isOpen { library.complete(t.id, undo: undo) } }
            case .trash: group("Delete") { for t in todos { library.delete(t.ref, undo: undo) } }
            case .area(let a), .areaTodos(let a): library.move(ids, to: .area(a), undo: undo)
            case .project(let p): library.move(ids, to: .project(p), undo: undo)
            case .allProjects, .deadlines, .repeating, .notes, .handwritten, .journal, .areaNotes, .areaBlog, .folder: break
            }
        }
        return true
    }

    // MARK: Projects and areas

    /// Completes a project straight away when nothing in it is open, and returns true. Otherwise returns false and
    /// does nothing: ask whether to complete or cancel the rest, then call `completeProject(_:cancelRemaining:)`.
    public func completeProject(_ id: UUID) -> Bool {
        guard library.openTodos(inProject: id).isEmpty else { return false }
        completeProject(id, cancelRemaining: false)
        return true
    }

    /// Completes a project with its open to-dos, completed or canceled, then leaves it if it's shown.
    public func completeProject(_ id: UUID, cancelRemaining: Bool) {
        perform { library.completeProject(id, cancelRemaining: cancelRemaining, undo: undo) }
        leave(project: id)
    }

    /// Deletes an area, project or folder with what's in it, or `keepingContents` an area or folder alone, leaving it if it's shown.
    public func deleteList(_ ref: RecordRef, keepingContents: Bool = false) {
        // Out of a folder, to the nearest thing it was in that's still there.
        let around: [NotePlace] = if case .folder(let f) = list { library.snapshot.path(of: f).reversed().map(\.place) } else { [] }
        perform { library.deleteList(ref, keepingContents: keepingContents, undo: undo) }
        // The list shown may have gone with it: the area or project itself, or a project in the area.
        switch list {
        case .project(let p) where library.snapshot.project(p) == nil: list = .today
        case .folder(let f) where library.snapshot.folder(f) == nil:
            let s = library.snapshot
            list = around.first { s.folder($0.folder) != nil || s.project($0.project) != nil || s.area($0.area) != nil }?.list ?? .today
        case _ where list.area.map({ library.snapshot.area($0) == nil }) ?? false: list = .today
        default: break
        }
    }

    private func leave(project id: UUID) {
        if list == .project(id) { list = library.snapshot.project(id)?.area.map { .area($0) } ?? .today }
    }

    // MARK: Helpers

    private func rows(of kind: ListSection.Kind) -> [UUID] {
        content.sections.first { $0.kind == kind }?.todos.map(\.id) ?? []
    }

    /// Whether a section is one of a grouped Today's groups by project or area.
    private func groupsByList(_ kind: ListSection.Kind) -> Bool { list == .today && groupsToday && kind != .evening && kind != .focus }

    /// Today's to-dos between Focus and This Evening, in the order they show ungrouped.
    private var dayRows: [UUID] {
        library.list(.today, completedSince: completedSince).sections.first { $0.kind == .plain }?.todos.map(\.id) ?? []
    }

    /// Puts to-dos between two neighbours in a section, in the order this list goes by. In a grouped Today they go
    /// right beside their neighbour in the ungrouped order, so the other to-dos keep their order there too.
    private func reorder(_ ids: [UUID], after: UUID?, before: UUID?, in kind: ListSection.Kind) {
        guard groupsByList(kind) else {
            library.reorder(ids, after: after, before: before, today: list.ordersByDay, section: rows(of: kind), undo: undo)
            return
        }
        let day = dayRows
        let others = day.filter { !ids.contains($0) }
        var after = after, before = before
        if let i = after.flatMap(others.firstIndex(of:)) {
            before = i + 1 < others.count ? others[i + 1] : nil
        } else if let i = before.flatMap(others.firstIndex(of:)) {
            after = i > 0 ? others[i - 1] : nil
        } else {
            return   // alone in its group: its place in Today stands
        }
        library.reorder(ids, after: after, before: before, today: true, section: day, undo: undo)
    }

    private func next(after id: UUID) -> UUID? {
        guard let s = content.sections.first(where: { $0.todos.contains { $0.id == id } }),
              let i = s.todos.firstIndex(where: { $0.id == id }), i + 1 < s.todos.count else { return nil }
        return s.todos[i + 1].id
    }
}

extension ListID {
    /// Today and Upcoming have their own order (`todayKey`), apart from each to-do's order in its list.
    var ordersByDay: Bool { self == .today || self == .upcoming }
}
