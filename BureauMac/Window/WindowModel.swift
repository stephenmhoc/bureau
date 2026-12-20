import BureauCore
import BureauKit
import Foundation
import Observation
import SwiftUI

/// A new to-do being typed, before it exists. It becomes a record only once it has a title, so an abandoned ⌘N leaves
/// nothing behind to sync or undo.
struct TodoDraft: Equatable {
    var placement: TodoPlacement
    /// Shown just below this to-do; otherwise at the end of `section`.
    var after: UUID?
    var section: ListSection.Kind
    var title = ""
    var notes = ""
}

/// A popover about to-dos, anchored on one row (or its open card), acting on `WindowModel.targets`.
struct EditorPopover: Hashable {
    enum Kind: Hashable { case when, deadline, move, tags, repeatRule }
    var kind: Kind
    var anchor: UUID
}

/// Lines pasted into a new to-do, waiting on the "one to-do per line?" sheet.
struct PastedLines: Identifiable, Equatable {
    let id = UUID()
    var lines: [String]
}

/// One window's state: which list is shown, what's selected or open, and every command the menus and views share.
/// The menus find the key window's model through `FocusedValues.windowModel`.
@MainActor
@Observable
final class WindowModel {
    let library: Library
    @ObservationIgnored weak var undo: UndoManager?

    var list: ListID = .today {
        didSet { if list != oldValue { leaveList() } }
    }
    var selection: Set<UUID> = []
    /// The to-do open as a card.
    var expanded: UUID?
    var draft: TodoDraft?
    var popover: EditorPopover?
    /// Each row's AppKit view, and the view hosting row popovers, to anchor popovers on rows.
    @ObservationIgnored var rowViews: [UUID: WeakView] = [:]
    @ObservationIgnored var popoverHost: WeakView?
    /// The window, and the open card's view, for `WindowEvents`.
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var cardView: WeakView?
    var searchText = ""
    var searchPresented = false
    var pasted: PastedLines?
    /// A project, area or heading whose title should take focus, just after it was made.
    var renaming: RecordRef?
    /// Asks before completing a project that still has open to-dos.
    var completingProject: UUID?
    /// Bumped to ask the list to take keyboard focus back from a card.
    var listFocusRequest = 0
    /// Bumped to focus the open card's tag field (⇧⌘T) or add a checklist item (⇧⌘C).
    var cardRequest: CardRequest?

    struct CardRequest: Equatable {
        enum Kind { case tags, checklist }
        var kind: Kind
        var serial = UUID()
    }

    /// ⇧⌘T / ⇧⌘C: with a card open, focus its tags or add a checklist item; otherwise open the first target.
    func request(_ kind: CardRequest.Kind) {
        if expanded == nil, let first = targets.first {
            if kind == .tags { show(.tags); return }
            open(first)
        }
        cardRequest = CardRequest(kind: kind)
    }

    init(library: Library) {
        self.library = library
    }

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    var content: ListContent { list == .trash ? library.trash() : library.list(list) }

    /// The to-dos on screen, top to bottom.
    var visibleTodos: [Todo] {
        if isSearching { return library.search(searchText) }
        return content.allTodos
    }

    /// The selection in screen order.
    var orderedSelection: [UUID] { visibleTodos.map(\.id).filter(selection.contains) }

    /// What a command acts on: the open card, otherwise the selection.
    var targets: [UUID] {
        if let expanded { return [expanded] }
        return orderedSelection
    }

    var hasTargets: Bool { !targets.isEmpty }
    /// A card or new to-do is being typed in; shortcuts that would steal text editing keys (⌘⌫, ⌘↑) stand down.
    var isEditing: Bool { expanded != nil || draft != nil }

    // MARK: Navigation

    func go(to id: ListID) {
        searchText = ""
        searchPresented = false
        list = id
    }

    /// Leaving a list lets to-dos checked there go to the Logbook, as in Things.
    private func leaveList() {
        if draft != nil { commitDraft() }
        selection = []
        expanded = nil
        popover = nil
        library.keepVisible = []
    }

    /// Shows a to-do in its own list, open, as search's Return does.
    func reveal(_ id: UUID) {
        guard let t = library.snapshot.todo(id) else { return }
        let s = library.snapshot
        let home: ListID
        if t.isDone { home = .logbook }
        else if let p = s.projectID(of: t) { home = .project(p) }
        else if let a = t.area { home = .area(a) }
        else if let w = t.when, w <= library.today { home = .today }
        else if t.when != nil { home = .upcoming }
        else if t.isSomeday { home = .someday }
        else { home = .inbox }
        go(to: home)
        open(id)
    }

    // MARK: Opening and closing cards

    func open(_ id: UUID) {
        if draft != nil { commitDraft() }
        guard library.snapshot.todo(id)?.state != .suggested else { return }
        selection = []
        expanded = id
    }

    func collapse() {
        if draft != nil { commitDraft() }
        let was = expanded
        expanded = nil
        popover = nil
        if let was, library.snapshot.todo(was) != nil { selection = [was] }
        listFocusRequest += 1
    }

    // MARK: New to-dos

    var canCreateTodo: Bool {
        if isSearching { return false }
        return defaultPlacement != nil
    }

    /// Where ⌘N puts a to-do in the current list, and the section it shows in: Today gives it today, a project gives
    /// it that project.
    var defaultPlacement: (placement: TodoPlacement, section: ListSection.Kind)? {
        switch list {
        case .inbox: (.inbox, .plain)
        case .today: (.today(evening: false), .plain)
        case .upcoming:
            { let d = library.today.adding(days: 1, calendar: library.calendar); return (.day(d), .day(d)) }()
        case .anytime: (.anytime, .plain)
        case .someday: (.someday, .plain)
        case .area(let a): (.area(a), .plain)
        case .project(let p): (.project(p), .plain)
        case .logbook, .trash: nil
        }
    }

    /// Where a to-do made just below `t` goes, so it joins the same group: This Evening, the same heading, the same day.
    func placement(beside t: Todo) -> (placement: TodoPlacement, section: ListSection.Kind) {
        let s = library.snapshot
        switch list {
        case .today: return (.today(evening: t.evening), t.evening ? .evening : .plain)
        case .upcoming:
            if let w = t.when, let section = content.sections.first(where: { $0.todos.contains { $0.id == t.id } }) {
                return (.day(w), section.kind)
            }
        case .project(let p):
            return (.project(p, heading: t.heading), t.heading.map { .heading($0) } ?? .plain)
        case .someday: return (.someday, section(of: t.id) ?? .plain)
        default: break
        }
        if let h = t.heading, let p = s.heading(h)?.project { return (.project(p, heading: h), section(of: t.id) ?? .plain) }
        if let p = t.project { return (.project(p), section(of: t.id) ?? .plain) }
        if let a = t.area { return (.area(a), section(of: t.id) ?? .plain) }
        if t.when == nil && !t.isSomeday { return (.inbox, .plain) }
        return (.anytime, section(of: t.id) ?? .plain)
    }

    func section(of id: UUID) -> ListSection.Kind? {
        content.sections.first { $0.todos.contains { $0.id == id } }?.kind
    }

    /// ⌘N: a new to-do in the current list. With a selection it goes just below it, as Things does.
    func newTodo() {
        if let last = orderedSelection.last, expanded == nil {
            newTodo(below: last)
            return
        }
        guard let d = defaultPlacement else { return }
        if draft != nil { commitDraft() }
        expanded = nil
        selection = []
        draft = TodoDraft(placement: d.placement, after: nil, section: d.section)
    }

    /// Space with a to-do selected: a new one directly below it, in the same group.
    func newTodo(below id: UUID) {
        guard !isSearching, let t = library.snapshot.todo(id), defaultPlacement != nil else { return }
        if draft != nil { commitDraft() }
        let p = placement(beside: t)
        expanded = nil
        selection = []
        draft = TodoDraft(placement: p.placement, after: id, section: p.section)
    }

    /// Saves the new to-do, if it has a title. Returns its id.
    @discardableResult
    func commitDraft(keepOpen: Bool = false) -> UUID? {
        guard let d = draft else { return nil }
        draft = nil
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let notes = d.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return add([title], like: d, notes: notes, keepOpen: keepOpen).first
    }

    /// Makes a to-do per title where the draft was, in order, as one undo step.
    @discardableResult
    func add(_ titles: [String], like d: TodoDraft, notes: String = "", keepOpen: Bool = false) -> [UUID] {
        undo?.beginUndoGrouping()
        defer {
            undo?.endUndoGrouping()
            undo?.setActionName(titles.count == 1 ? "New To-Do" : "New To-Dos")
        }
        var ids: [UUID] = []
        var after = d.after
        let nextInSection = d.after.flatMap { a in
            content.sections.first { $0.kind == d.section }.flatMap { s in
                s.todos.firstIndex { $0.id == a }.flatMap { i in i + 1 < s.todos.count ? s.todos[i + 1].id : nil }
            }
        }
        for title in titles {
            let extra: Fields = notes.isEmpty ? [:] : ["notes": .string(notes)]
            guard let id = library.addTodo(title, at: d.placement, after: after, fields: extra, undo: undo) else { continue }
            // Today keeps its own order; put the new to-do where it was typed rather than at the end.
            if after != nil, list.usesTodayOrder {
                library.reorder([id], after: after, before: nextInSection, today: true, undo: undo)
            }
            ids.append(id)
            after = id
        }
        if keepOpen, let first = ids.first {
            expanded = first
        } else {
            selection = Set(ids)
        }
        return ids
    }

    /// The title of the new to-do got several lines, by pasting: offer one to-do per line, as Things does.
    func draftTitleChanged(_ text: String) {
        guard var d = draft else { return }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if text.contains(where: \.isNewline) {
            if lines.count > 1 {
                d.title = text
                draft = d
                pasted = PastedLines(lines: lines)
                return
            }
            // One line and a newline: Return, if the field took it as text. Save it, as Return does.
            d.title = lines.first ?? ""
            draft = d
            commitDraft()
            listFocusRequest += 1
            return
        } else {
            d.title = text
        }
        draft = d
    }

    /// The paste sheet's answer.
    func resolvePaste(separate: Bool) {
        guard let p = pasted, var d = draft else { pasted = nil; return }
        pasted = nil
        if separate {
            draft = nil
            add(p.lines, like: d)
        } else {
            d.title = p.lines.joined(separator: " ")
            draft = d
        }
    }

    // MARK: Item commands

    /// ⌘K: completes, or reopens when everything targeted is already done.
    func complete(canceled: Bool = false) {
        let ids = targets
        guard !ids.isEmpty else { return }
        let todos = ids.compactMap(library.snapshot.todo)
        let reopen = todos.allSatisfy(\.isDone)
        group(canceled ? "Cancel" : reopen ? "Reopen" : "Complete") {
            for t in todos {
                if reopen { library.reopen(t.id, undo: undo) }
                else if !t.isDone { library.complete(t.id, canceled: canceled, undo: undo) }
            }
        }
    }

    func setWhen(_ choice: WhenChoice?) {
        guard hasTargets else { return }
        library.setWhen(targets, choice, undo: undo)
    }

    /// ⌃] / ⌃[: the start date one day later or earlier.
    func shiftWhen(by days: Int) {
        let todos = targets.compactMap(library.snapshot.todo)
        guard !todos.isEmpty else { return }
        group("Change When") {
            for t in todos {
                let from = t.when ?? library.today
                var next = from.adding(days: days, calendar: library.calendar)
                if next < library.today { next = library.today }
                library.setWhen([t.id], .day(next, evening: t.evening && next == library.today), undo: undo)
            }
        }
    }

    func delete() {
        let ids = targets
        guard !ids.isEmpty else { return }
        let next = neighbour(after: ids)
        group("Delete") {
            for id in ids { library.delete(RecordRef(.todo, id), undo: undo) }
        }
        expanded = nil
        selection = next.map { [$0] } ?? []
    }

    /// The to-do to select after these leave the list.
    private func neighbour(after ids: [UUID]) -> UUID? {
        let all = visibleTodos.map(\.id)
        guard let last = ids.compactMap({ all.firstIndex(of: $0) }).max() else { return nil }
        return all[(last + 1)...].first { !ids.contains($0) } ?? all[..<last].last { !ids.contains($0) }
    }

    func duplicate() {
        let todos = targets.compactMap(library.snapshot.todo)
        guard !todos.isEmpty else { return }
        var made: [UUID] = []
        group("Duplicate") {
            for t in todos {
                var f: Fields = [:]
                if !t.notes.isEmpty { f["notes"] = .string(t.notes) }
                if !t.tags.isEmpty { f["tags"] = .array(t.tags.map { .string($0) }) }
                if !t.checklist.isEmpty {
                    f["checklist"] = .array(t.checklist.map { .object(["id": .ref(.v7()), "title": .string($0.title), "done": .bool($0.done)]) })
                }
                if let w = t.when { f["when"] = .string(w.description) }
                if t.isSomeday { f["when"] = "someday" }
                if t.evening { f["evening"] = true }
                if let d = t.deadline { f["deadline"] = .string(d.description) }
                if let r = t.repeatRule { f["repeat"] = r }
                let place: TodoPlacement = {
                    if let h = t.heading, let p = library.snapshot.heading(h)?.project { return .project(p, heading: h) }
                    if let p = t.project { return .project(p) }
                    if let a = t.area { return .area(a) }
                    return .inbox
                }()
                if let id = library.addTodo(t.title, at: place, after: t.id, fields: f, undo: undo) {
                    if list.usesTodayOrder {
                        let next = nextID(after: t.id)
                        library.reorder([id], after: t.id, before: next, today: true, undo: undo)
                    }
                    made.append(id)
                }
            }
        }
        expanded = nil
        selection = Set(made)
    }

    private func nextID(after id: UUID) -> UUID? {
        guard let s = content.sections.first(where: { $0.todos.contains { $0.id == id } }),
              let i = s.todos.firstIndex(where: { $0.id == id }), i + 1 < s.todos.count else { return nil }
        return s.todos[i + 1].id
    }

    /// ⌘↑ / ⌘↓: moves the selection one place within its section.
    func moveSelection(up: Bool) {
        let ids = orderedSelection
        guard !ids.isEmpty, canReorder, let kind = section(of: ids[0]),
              let s = content.sections.first(where: { $0.kind == kind }) else { return }
        let others = s.todos.map(\.id).filter { !ids.contains($0) }
        guard let first = s.todos.firstIndex(where: { $0.id == ids[0] }) else { return }
        // Where the block sits among the others now.
        let slot = s.todos[..<first].filter { !ids.contains($0.id) }.count
        let target = up ? slot - 1 : slot + 1
        guard target >= 0, target <= others.count else { return }
        let before = target < others.count ? others[target] : nil
        let after = target > 0 ? others[target - 1] : nil
        library.reorder(ids.filter { id in s.todos.contains { $0.id == id } }, after: after, before: before,
                        today: list.usesTodayOrder, undo: undo)
    }

    var canReorder: Bool {
        guard !isSearching else { return false }
        switch list {
        case .logbook, .trash: return false
        default: return true
        }
    }

    func show(_ kind: EditorPopover.Kind) {
        guard let anchor = targets.first else { return }
        popover = EditorPopover(kind: kind, anchor: anchor)
    }

    func applyTags(_ tags: [String], adding: Bool) {
        let todos = targets.compactMap(library.snapshot.todo)
        group("Change Tags") {
            for t in todos {
                var mine = t.tags
                for tag in tags {
                    if adding { if !mine.contains(tag) { mine.append(tag) } } else { mine.removeAll { $0 == tag } }
                }
                library.setTags(t.id, mine, undo: undo)
            }
        }
    }

    func setDeadline(_ day: Day?) {
        let ids = targets
        group("Change Deadline") {
            for id in ids { library.setDeadline(id, day, undo: undo) }
        }
    }

    func move(to placement: TodoPlacement) {
        let ids = targets
        guard !ids.isEmpty else { return }
        library.move(ids, to: placement, undo: undo)
    }

    // MARK: Suggestions

    func acceptAllSuggestions() {
        let ids = content.suggested.map(\.id)
        group("Add To-Dos") {
            for id in ids { library.accept(id, undo: undo) }
        }
    }

    // MARK: Drag and drop

    /// To-dos dropped into a section at `index` (counted among the section's rows as shown). Changing section changes
    /// what it means: This Evening sets evening, a heading moves into it, an Upcoming day reschedules.
    @discardableResult
    func drop(_ ids: [UUID], into kind: ListSection.Kind, at index: Int?) -> Bool {
        guard canReorder, !ids.isEmpty, let section = content.sections.first(where: { $0.kind == kind }) else { return false }
        let moving = ids.compactMap(library.snapshot.todo)
        guard !moving.isEmpty else { return false }
        let rows = section.todos
        let i = min(index ?? rows.count, rows.count)
        let before = rows[i...].first { !ids.contains($0.id) }?.id
        let after = rows[..<i].last { !ids.contains($0.id) }?.id
        group("Move") {
            regroup(moving, into: kind)
            library.reorder(moving.map(\.id), after: after, before: before, today: list.usesTodayOrder, undo: undo)
        }
        selection = Set(moving.map(\.id))
        return true
    }

    /// Changes what has to change for to-dos to belong in a section of this list.
    private func regroup(_ todos: [Todo], into kind: ListSection.Kind) {
        let s = library.snapshot
        let today = library.today
        switch (list, kind) {
        case (.today, .evening):
            let ids = todos.filter { !$0.evening || ($0.when.map { $0 > today } ?? true) }.map(\.id)
            if !ids.isEmpty { library.setWhen(ids, .day(today, evening: true), undo: undo) }
        case (.today, .plain):
            let ids = todos.filter { $0.evening || ($0.when.map { $0 > today } ?? true) }.map(\.id)
            if !ids.isEmpty { library.setWhen(ids, .day(today), undo: undo) }
        case (.project(let p), .heading(let h)):
            let ids = todos.filter { $0.heading != h }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .project(p, heading: h), undo: undo) }
        case (.project(let p), .plain):
            let ids = todos.filter { $0.heading != nil || s.projectID(of: $0) != p }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .project(p), undo: undo) }
        case (.upcoming, .day(let d)):
            let ids = todos.filter { $0.when != d }.map(\.id)
            if !ids.isEmpty { library.setWhen(ids, .day(d), undo: undo) }
        case (_, .project(let p)):
            let ids = todos.filter { s.projectID(of: $0) != p }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .project(p), undo: undo) }
        case (_, .area(let a)):
            let ids = todos.filter { $0.area != a || $0.project != nil || $0.heading != nil }.map(\.id)
            if !ids.isEmpty { library.move(ids, to: .area(a), undo: undo) }
        default:
            break
        }
    }

    /// To-dos dropped on a sidebar list: Today schedules them, a project moves them there, the Logbook completes them.
    @discardableResult
    func drop(_ ids: [UUID], onSidebar target: ListID) -> Bool {
        let todos = ids.compactMap(library.snapshot.todo)
        guard !todos.isEmpty else { return false }
        let ids = todos.map(\.id)
        switch target {
        case .inbox: library.move(ids, to: .inbox, undo: undo)
        case .today: library.setWhen(ids, .day(library.today), undo: undo)
        case .upcoming: library.setWhen(ids, .day(library.today.adding(days: 1, calendar: library.calendar)), undo: undo)
        case .anytime: library.setWhen(ids, nil, undo: undo)
        case .someday: library.setWhen(ids, .someday, undo: undo)
        case .logbook: group("Complete") { for t in todos where t.isOpen { library.complete(t.id, undo: undo) } }
        case .trash: group("Delete") { for t in todos { library.delete(t.ref, undo: undo) } }
        case .area(let a): library.move(ids, to: .area(a), undo: undo)
        case .project(let p): library.move(ids, to: .project(p), undo: undo)
        }
        return true
    }

    func dragPayload(for id: UUID) -> TodoDrag {
        let ids = selection.contains(id) ? orderedSelection : [id]
        let titles = ids.compactMap { library.snapshot.todo($0)?.title }
        return TodoDrag(ids: ids, text: titles.joined(separator: "\n"))
    }

    // MARK: Projects, areas, headings

    /// The area a new project goes in: the one shown, or the shown project's.
    private var currentArea: UUID? {
        switch list {
        case .area(let a): a
        case .project(let p): library.snapshot.project(p)?.area
        default: nil
        }
    }

    func newProject() {
        guard let id = library.addProject("New Project", area: currentArea, undo: undo) else { return }
        go(to: .project(id))
        renaming = RecordRef(.project, id)
    }

    func newArea() {
        guard let id = library.addArea("New Area", undo: undo) else { return }
        go(to: .area(id))
        renaming = RecordRef(.area, id)
    }

    var canAddHeading: Bool { if case .project = list, !isSearching { true } else { false } }

    func newHeading() {
        guard case .project(let p) = list, let id = library.addHeading("New Heading", project: p, undo: undo) else { return }
        renaming = RecordRef(.heading, id)
    }

    /// Completing a project: straight away when nothing's left, otherwise ask what to do with the rest.
    func completeProject(_ id: UUID) {
        let open = library.snapshot.todos.filter { library.snapshot.projectID(of: $0) == id && $0.isOpen }
        if open.isEmpty {
            library.completeProject(id, undo: undo)
            leaveProject(id)
        } else {
            completingProject = id
        }
    }

    func finishCompletingProject(cancelRemaining: Bool) {
        guard let id = completingProject else { return }
        completingProject = nil
        if cancelRemaining {
            group("Complete Project") {
                for t in library.snapshot.todos where library.snapshot.projectID(of: t) == id && t.isOpen {
                    library.complete(t.id, canceled: true, undo: undo)
                }
                library.completeProject(id, undo: undo)
            }
        } else {
            library.completeProject(id, undo: undo)
        }
        leaveProject(id)
    }

    private func leaveProject(_ id: UUID) {
        if list == .project(id) { go(to: library.snapshot.project(id)?.area.map { .area($0) } ?? .anytime) }
    }

    func deleteList(_ ref: RecordRef) {
        library.delete(ref, undo: undo)
        if list == .project(ref.id) || list == .area(ref.id) { go(to: .today) }
    }

    // MARK: Helpers

    private func group(_ action: String, _ body: () -> Void) {
        undo?.beginUndoGrouping()
        body()
        undo?.endUndoGrouping()
        undo?.setActionName(action)
    }
}

extension FocusedValues {
    /// The key window's model, for the menus.
    @Entry var windowModel: WindowModel?
}
