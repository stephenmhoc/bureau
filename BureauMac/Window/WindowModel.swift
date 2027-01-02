import AppKit
import BureauCore
import BureauKit
import Foundation
import Observation
import SwiftUI

/// A new to-do being typed, before it exists. It becomes a record only once something is typed, so an abandoned ⌘N
/// leaves nothing behind to sync or undo.
struct TodoDraft: Equatable {
    var placement: TodoPlacement
    /// Shown just below this to-do; otherwise at the end of `section`.
    var after: UUID?
    var section: ListSection.Kind
    var title = ""
    var notes = ""

    var hasText: Bool { !(title + notes).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// A popover about to-dos, anchored on one row (or its open card), acting on `WindowModel.targets`.
struct EditorPopover: Hashable {
    enum Kind: Hashable { case when, deadline, move, tags, repeatRule, linkNote }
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
///
/// The rules behind the commands (where a new to-do goes, what a drop means, completing a project, keeping checked
/// rows for a moment) live in BureauKit's `ListSession`, which the iPhone shares. This is the Mac's glue around it:
/// selection, the open card, the draft row, popovers and focus.
@MainActor
@Observable
final class WindowModel {
    let library: Library
    /// This window's list, kept done rows and errors.
    let session: ListSession

    var undo: UndoManager? {
        get { session.undo }
        set { session.undo = newValue; UndoTimes.follow(newValue) }
    }

    var list: ListID {
        get { session.list }
        set {
            let old = session.list
            if newValue != old {
                saveEdits()
                // Its text couldn't be saved, which the window says: it stays open rather than losing it.
                if library.lastError != nil, [cardText, headerText].contains(where: { $0?.isUnsaved ?? false }) { return }
            }
            session.list = newValue
            if newValue != old { leaveList() }
        }
    }
    /// The last change from this window that couldn't be made, for its alert.
    var lastError: String? {
        get { session.lastError }
        set { session.lastError = newValue }
    }
    /// Today grouped by project or area, as Settings › General chooses.
    var groupsToday: Bool {
        get { session.groupsToday }
        set {
            // A new to-do being typed, or an open card, belongs to a section that may not be there afterwards.
            if newValue != session.groupsToday, list == .today {
                if draft != nil { commitDraft() }
                expanded = nil
            }
            session.groupsToday = newValue
        }
    }

    /// Whether a row in `list` names its project or area: not under a header that does.
    func showsContext(of todo: Todo, in list: ListID) -> Bool {
        if list == .today, groupsToday, !isSearching, !todo.evening, !todo.focus { return false }
        return list.showsContext
    }

    var selection: Set<UUID> = []
    /// What's open in the Trash, with what was deleted along with it.
    var openedTrash: Set<UUID> = []

    // Notes: see `WindowModel+Notes`.

    /// The notes selected in a notes list's column; one alone is open beside it.
    var noteSelection: Set<UUID> = [] {
        didSet { if noteSelection != oldValue { followNoteSelection() } }
    }
    /// The open note, beside its column or over another list.
    var noteEditor: NoteEditor?
    /// The note chosen in the search results, beside them.
    var foundEditor: NoteEditor?
    /// The search it was found by.
    @ObservationIgnored var foundFor: [String] = []
    /// There's room for it.
    @ObservationIgnored var showsFound = false
    /// The results, top to bottom.
    var foundOrder: [UUID] = []
    var searchScope: SearchScope = .all
    @ObservationIgnored var recentEditors: [NoteEditor] = []
    /// The note last open in each notes list.
    @ObservationIgnored var lastNotes: [ListID: UUID] = [:]
    /// The Move picker over several notes.
    var isMovingNotes = false
    /// The Tags picker, over these notes.
    var taggingNotes: [UUID] = []
    /// Bumped to ask the column for the keyboard.
    var noteListFocusRequest = 0
    /// A new note is about to take the keyboard, so the column mustn't.
    @ObservationIgnored var wantsNoteFocus = false

    /// The to-do open as a card, always one the list shows: setting one it doesn't show opens nothing, and one deleted
    /// elsewhere is closed. Closing saves what was typed. Opening and closing animate, inside `withAnimation`, since
    /// the table only animates rows changed inside one.
    var expanded: UUID? {
        get { openCard.flatMap { library.snapshot.todo($0) == nil ? nil : $0 } }
        set {
            guard newValue != openCard else { return }
            let shown = session.content
            let visible = unfolded.allTodos
            let newValue = isSearching ? nil : newValue.flatMap { id in visible.contains { $0.id == id } ? id : nil }
            closeCardText()
            cardSpot = newValue.flatMap { CardSpot(of: $0, in: shown) }
            cardText = newValue.flatMap(library.snapshot.todo).map { RecordText($0, library: library) { [weak self] in self?.undo } }
            let animation = Motion.card(reduce: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            cardOpened = newValue.flatMap { id in
                animation == nil ? nil : CardOpening(id: id, at: Date(), rowHeight: rowViews[id]?.view?.bounds.height ?? 44)
            }
            withAnimation(animation) { openCard = newValue }
        }
    }
    private var openCard: UUID?
    private var cardSpot: CardSpot?
    /// What's typed in the open card.
    private(set) var cardText: RecordText?
    /// What's typed in the header of the project or area shown.
    private(set) var headerText: RecordText?
    /// The to-do New Repeating To-Do made, until its card closes: left blank, it goes again.
    @ObservationIgnored var blankTodo: UUID?
    /// The card opened last, for it to grow out of its row; nil with Reduce Motion.
    private(set) var cardOpened: CardOpening?
    var draft: TodoDraft?
    var popover: EditorPopover?
    /// Each row's AppKit view, and the view hosting row popovers, to anchor popovers on rows.
    @ObservationIgnored var rowViews: [UUID: WeakView] = [:]
    @ObservationIgnored var popoverHost: WeakView?
    /// The window, and the open card's view, for `WindowEvents`.
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored var cardView: WeakView?
    /// The click being handled closed a card or a new to-do, which is all it should do on the line for the rest of Today.
    @ObservationIgnored var clickClosedCard = false
    var searchText = "" {
        // Results have no cards or new to-dos in them, nor a note over the list.
        didSet {
            guard isSearching else {
                closeFound()
                (searchScope, foundOrder) = (.all, [])
                return
            }
            // So the search finds what was just typed.
            noteEditor?.flush()
            leaveNote()
            if draft != nil { commitDraft() }
            if openCard != nil { expanded = nil }
        }
    }
    var searchPresented = false
    var pasted: PastedLines?
    /// A project, area or heading whose title should take focus, just after it was made.
    var renaming: RecordRef?
    /// Asks before completing a project that still has open to-dos.
    var completingProject: UUID?
    /// Asks before deleting an area or project with something in it.
    var deletingList: RecordRef?
    /// Asks before deleting from the Trash for good.
    var purging: PurgeRequest?
    /// The record whose History is shown, in a sheet.
    var history: HistoryTarget?
    /// What I've begun to say to an agent about a to-do, by to-do.
    var agentWords: [UUID: String] = [:]
    /// The finished to-do whose card asks what's still to do.
    var sendingBack: UUID?
    /// Bumped to ask the list to take keyboard focus back from a card.
    var listFocusRequest = 0
    /// A checklist item for the open card to put the cursor in, which the card then clears.
    var focusingItem: UUID?
    /// Saves the heading being renamed, while one is.
    @ObservationIgnored var commitHeadingName: (() -> Void)?

    /// ⇧⌘C: a new checklist item in the open card, or in the first target's, opened for it.
    func addChecklistItem() {
        if expanded == nil, let first = targets.first { open(first) }
        guard let cardText else { return }
        let item = ChecklistItem(title: "")
        cardText.shown.checklist.append(item)
        focusingItem = item.id
    }

    /// For what notes need besides the library: their images, and the server's History.
    @ObservationIgnored private(set) weak var app: AppModel?
    /// History is open beside the note, and stays open from one note to the next.
    var showsNoteHistory = false

    init(library: Library, app: AppModel? = nil) {
        self.library = library
        self.app = app
        session = ListSession(library: library)
        session.animating = { body in Self.animated(body) }
        session.shows = { [weak self] t in self.map { $0.isShown(t, tag: $0.activeTag) } ?? true }
        headerText = makeHeaderText()
    }

    // MARK: Text being typed

    private func makeHeaderText() -> RecordText? {
        let ref: RecordRef
        switch list {
        case .project(let id): ref = RecordRef(.project, id)
        case .area(let id): ref = RecordRef(.area, id)
        case .folder(let id): ref = RecordRef(.folder, id)
        default: return nil
        }
        guard let content = RecordText.content(of: ref, in: library.snapshot) else { return nil }
        return RecordText(ref, content, library: library) { [weak self] in self?.undo }
    }

    /// Saves what's typed in the open card and the header, so a command acts on the text on screen. Every command
    /// that acts on `targets` goes through this, by `commandTargets()`.
    func flushEdits() {
        cardText?.finish()
        headerText?.finish()
        commitHeadingName?()
    }

    /// Saves everything being typed in this window, a new to-do too: for quitting, closing it or leaving the list.
    func saveEdits() {
        flushEdits()
        noteEditor?.flush()
        foundEditor?.flush()
        if draft != nil { commitDraft() }
    }

    /// `targets`, with what's typed in them saved first.
    func commandTargets() -> [UUID] {
        flushEdits()
        return targets
    }

    private func closeCardText() {
        cardText?.finish()
        cardText = nil
        sendingBack = nil
        if let id = blankTodo, id == openCard {
            blankTodo = nil
            if let t = library.snapshot.todo(id), t.title.isEmpty, t.notes.isEmpty, t.checklist.isEmpty, t.isOpen, !t.isRepeating {
                library.discardBlank(t.ref)
            }
        }
    }

    /// Runs a change that moves rows, adds them or takes them away inside an animation, so the list's table slides
    /// rows into place as Things does. An `.animation(_:value:)` on the List alone isn't enough on the Mac: the table
    /// only animates inserting and removing rows for changes made inside one. Reduce Motion turns it off.
    static func animated<T>(_ body: () -> T) -> T {
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        return withAnimation(Motion.rows(reduce: reduce)) { body() }
    }

    var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The tag Today or Deadlines is filtered by; nil shows everything.
    var tagFilter: String?
    /// A project without its to-dos for later.
    var hideLater = false

    /// Today and Deadlines filter by tag, as in Things: the tags on their rows, in the order they first appear.
    var filterTags: [String] { Self.filterTags(of: wholeContent, in: list) }

    private static func filterTags(of content: ListContent, in list: ListID) -> [String] {
        guard list == .today || list == .deadlines else { return [] }
        var seen: [String] = []
        for t in content.allTodos { for tag in t.tags where !seen.contains(tag) { seen.append(tag) } }
        return seen
    }

    /// The tag filtering the list now. One no row has any more filters nothing.
    var activeTag: String? { tagFilter.flatMap { filterTags.contains($0) ? $0 : nil } }

    /// The list as shown: filtered, and Today with what isn't in Focus folded away. The open card stays.
    /// Everything that goes by what's on screen (the selection, the next row) reads this.
    var content: ListContent { session.folded(unfolded, keeping: openCard) }

    /// Brings out the to-dos in Today that aren't in Focus, or folds them away.
    func toggleRest() {
        Self.animated { session.showsRest.toggle() }
        deselectHidden()
    }

    /// Nothing stays selected once it's folded away.
    func deselectHidden() {
        guard !isSearching, content.rest?.isOpen == false else { return }
        let shown = selection.intersection(content.allTodos.map(\.id))
        if shown != selection { selection = shown }
    }

    /// The list filtered by tag, or without a project's later to-dos when they're hidden, with nothing folded: what's printed.
    var unfolded: ListContent {
        var c = wholeContent
        let tag = activeTag
        for i in c.sections.indices { c.sections[i].todos.removeAll { !isShown($0, tag: tag) } }
        if tag != nil {
            c.sections.removeAll { $0.kind != .plain && $0.todos.isEmpty }
            // With nothing in Focus above it, it's all of Today.
            if list == .today, !c.sections.contains(where: { $0.kind == .focus }) {
                for i in c.sections.indices where c.sections[i].kind == .plain { c.sections[i].title = nil }
            }
        }
        return c
    }

    private var hidesLater: Bool { if case .project = list { hideLater } else { false } }

    /// Whether the filters above leave a to-do on screen. The session asks too, so a drop lands among the rows shown.
    private func isShown(_ t: Todo, tag: String?) -> Bool {
        if t.id == openCard { return true }
        if let tag, !t.tags.contains(tag) { return false }
        return !(hidesLater && t.isOpen && (t.when.map { $0 > library.today } ?? false))
    }

    /// The whole list, whatever is filtered, with the open card where it was opened.
    var wholeContent: ListContent {
        guard let openCard, let cardSpot, let todo = library.snapshot.todo(openCard) else { return session.content }
        return cardSpot.placing(todo, in: session.content)
    }

    /// The to-dos on screen, top to bottom.
    var visibleTodos: [Todo] {
        // Those listed, once they are.
        if isSearching { return foundOrder.isEmpty ? library.search(searchText) : foundOrder.compactMap(library.snapshot.todo) }
        return content.allTodos
    }

    /// The selection in screen order.
    var orderedSelection: [UUID] { visibleTodos.map(\.id).filter(selection.contains) }

    /// What a command acts on: the open card, otherwise the selection.
    var targets: [UUID] {
        // A note over the list hides its to-dos.
        if !isSearching, list.isNotes || noteEditor != nil { return [] }
        if let expanded { return [expanded] }
        return orderedSelection
    }

    var hasTargets: Bool { !targets.isEmpty }
    /// A card or new to-do is being typed in; shortcuts that would steal text editing keys (⌘⌫, ⌘↑) stand down.
    var isEditing: Bool { expanded != nil || draft != nil }
    /// The floating When, Move, Tags and Deadline bar: while to-dos are selected, except in the Trash.
    var showsSelectionBar: Bool { !isSearching && !isEditing && list != .trash && !orderedSelection.isEmpty }

    // MARK: Navigation

    func go(to id: ListID) {
        searchText = ""
        searchPresented = false
        leaveNote()
        list = id
    }

    /// Leaving a list lets to-dos checked there go to the Logbook (the session logs them), as in Things.
    private func leaveList() {
        selection = []
        expanded = nil
        popover = nil
        tagFilter = nil
        hideLater = false
        openedTrash = []
        headerText = makeHeaderText()
        closeNote()
        noteSelection = []
        isMovingNotes = false
        taggingNotes = []
        openLastNote()
    }

    /// Goes to Today once the project, area or folder shown is deleted, in another window or on another device.
    func leaveIfListIsGone() {
        if !list.exists(in: library) { go(to: .today) }
    }

    /// Shows a to-do in its own list, open, as search's Return does.
    func reveal(_ id: UUID) {
        guard let home = session.home(of: id) else { return }
        go(to: home)
        tagFilter = nil
        hideLater = false
        openCard(id)
    }

    /// Items › Show in Area (⌘L): the selected to-do's project or area, with it selected there, as in Things.
    var showInListTarget: (todo: UUID, list: ListID)? {
        guard !isEditing, targets.count == 1, let id = targets.first else { return nil }
        let s = library.snapshot
        guard let t = s.todo(id) else { return nil }
        let home: ListID
        if let p = s.projectID(of: t) { home = .project(p) } else if let a = t.area { home = .area(a) } else { return nil }
        return home == list ? nil : (id, home)
    }

    func showInList() {
        guard let target = showInListTarget else { return }
        go(to: target.list)
        selection = [target.todo]
    }

    /// Items › Log Completed (⇧⌘Y): checked rows leave for the Logbook now rather than after their moment.
    func logCompleted() {
        Self.animated { session.logCompleted() }
    }

    // MARK: Opening and closing cards

    /// Opens a to-do's card. One this list has no card for (a search result, or a project's logged to-do) opens in its
    /// own list.
    func open(_ id: UUID) {
        // What's in the Trash can't be written in: see `toggleTrash`.
        if list == .trash, !isSearching { return }
        if isSearching || !unfolded.allTodos.contains(where: { $0.id == id }) { reveal(id) } else { openCard(id) }
    }

    private func openCard(_ id: UUID) {
        if draft != nil { commitDraft() }
        guard library.snapshot.todo(id)?.state != .suggested else { return }
        selection = []
        expanded = id
    }

    /// - Parameter refocusingList: gives the list the keyboard, unless a click is about to put it somewhere else.
    func collapse(refocusingList: Bool = true) {
        if draft != nil { commitDraft() }
        let was = expanded
        expanded = nil
        popover = nil
        if let was, visibleTodos.contains(where: { $0.id == was }) { selection = [was] }
        if refocusingList { listFocusRequest += 1 }
    }

    // MARK: New to-dos

    var canCreateTodo: Bool {
        if isSearching { return false }
        return defaultPlacement != nil
    }

    /// Where ⌘N puts a to-do in the current list, and the section it shows in.
    var defaultPlacement: (placement: TodoPlacement, section: ListSection.Kind)? { session.defaultPlacement }

    /// Where a to-do made just below `t` goes, so it joins the same group: This Evening, the same heading, the same day.
    func placement(beside t: Todo) -> (placement: TodoPlacement, section: ListSection.Kind) { session.placement(beside: t) }

    func section(of id: UUID) -> ListSection.Kind? { session.section(of: id) }

    /// ⌘N: a new to-do in the current list. With a selection it goes just below it, as Things does.
    func newTodo() {
        leaveNote()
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

    /// Saves the new to-do, if anything was typed. Returns its id.
    @discardableResult
    func commitDraft(keepOpen: Bool = false) -> UUID? {
        guard let d = draft else { return nil }
        draft = nil
        guard d.hasText else { return nil }
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = d.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        return add([title], like: d, notes: notes, keepOpen: keepOpen).first
    }

    /// Makes a to-do per title where the draft was, in order, as one undo step.
    @discardableResult
    func add(_ titles: [String], like d: TodoDraft, notes: String = "", keepOpen: Bool = false) -> [UUID] {
        let ids = addTodos(titles, at: d.placement, after: d.after, section: d.section, notes: notes)
        // This device doesn't sync the Inbox, so they went to a list it does: follow them there.
        if list == .inbox, let home = library.unfiledHome { go(to: home) }
        if keepOpen, let first = ids.first {
            expanded = first
        } else {
            selection = Set(ids)
        }
        return ids
    }

    /// New to-dos in a list filtered by tag get the tag, or they'd vanish at once.
    func addTodos(_ titles: [String], at placement: TodoPlacement, after: UUID?, section: ListSection.Kind, notes: String = "") -> [UUID] {
        var ids: [UUID] = []
        defer { session.reveal(ids) }
        guard let tag = activeTag else {
            ids = session.add(titles, at: placement, after: after, section: section, notes: notes)
            return ids
        }
        groupUndo(titles.count == 1 ? "New To-Do" : "New To-Dos") {
            ids = session.add(titles, at: placement, after: after, section: section, notes: notes)
            for id in ids { library.setTags(id, [tag], undo: undo) }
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
        let ids = commandTargets()
        Self.animated { session.complete(ids, canceled: canceled) }
    }

    /// A row's or card's checkbox.
    func toggleDone(_ id: UUID) {
        flushEdits()
        Self.animated { session.toggleDone(id) }
    }

    func setWhen(_ choice: WhenChoice?, at time: TimeOfDay? = nil) {
        let ids = commandTargets()
        guard !ids.isEmpty else { return }
        Self.animated { session.perform { library.setWhen(ids, choice, at: time, undo: undo) } }
    }

    func setFocus(_ on: Bool) {
        let ids = commandTargets()
        guard !ids.isEmpty else { return }
        Self.animated { session.perform { library.setFocus(ids, on, undo: undo) } }
    }

    /// Dropped on the line for the rest of Today.
    func takeOutOfFocus(_ ids: [UUID]) {
        flushEdits()
        Self.animated { session.takeOutOfFocus(ids) }
        deselectHidden()
    }

    /// Whether everything a command acts on is in Focus already.
    var targetsAreFocus: Bool {
        // Not `commandTargets`, which ends what's being typed: the menu bar asks at any time.
        let todos = targets.compactMap(library.snapshot.todo).filter(\.isOpen)
        return !todos.isEmpty && todos.allSatisfy(\.focus)
    }

    /// What's done has no place in Focus.
    var hasOpenTarget: Bool { targets.compactMap(library.snapshot.todo).contains(where: \.isOpen) }

    /// ⌃] / ⌃[: the start date one day later or earlier.
    func shiftWhen(by days: Int) {
        let todos = commandTargets().compactMap(library.snapshot.todo)
        guard !todos.isEmpty else { return }
        Self.animated { group("Change When") {
            for t in todos {
                let from = t.when ?? library.today
                var next = from.adding(days: days, calendar: library.calendar)
                if next < library.today { next = library.today }
                library.setWhen([t.id], .day(next, evening: t.evening && next == library.today), undo: undo)
            }
        } }
    }

    func delete() {
        let ids = commandTargets()
        guard !ids.isEmpty else { return }
        let next = neighbour(after: ids)
        Self.animated { session.delete(ids) }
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
        let ids = commandTargets()
        guard !ids.isEmpty else { return }
        let made = Self.animated { session.duplicate(ids) }
        expanded = nil
        selection = Set(made)
    }

    /// ⌘↑ / ⌘↓: moves the selection one place within its section.
    func moveSelection(up: Bool) {
        let ids = orderedSelection
        guard canReorder, let first = ids.first,
              let rows = content.sections.first(where: { $0.todos.contains { $0.id == first } })?.todos.map(\.id) else { return }
        // Past the rows a filter hides too, until it moves among those shown.
        let others = rows.filter { !ids.contains($0) }
        let slot = rows.prefix { $0 != first }.count
        let past = up ? (slot > 0 ? others[slot - 1] : nil) : (slot < others.count ? others[slot] : nil)
        guard let past else { return }
        Self.animated { groupUndo("Reorder") {
            for _ in 0..<wholeContent.count {
                session.move(ids, up: up)
                let now = wholeContent.allTodos.map(\.id)
                guard let me = now.firstIndex(of: first), let it = now.firstIndex(of: past), (me < it) != up else { break }
            }
        } }
    }

    var canReorder: Bool { !isSearching && session.canReorder }

    func show(_ kind: EditorPopover.Kind) {
        guard let anchor = targets.first else { return }
        popover = EditorPopover(kind: kind, anchor: anchor)
    }

    func applyTags(_ tags: [String], adding: Bool) {
        let ids = commandTargets()
        session.perform { library.changeTags(ids, tags, adding: adding, undo: undo) }
    }

    func setDeadline(_ day: Day?) {
        let ids = commandTargets()
        group("Change Deadline") {
            for id in ids { library.setDeadline(id, day, undo: undo) }
        }
    }

    func move(to placement: TodoPlacement) {
        let ids = commandTargets()
        guard !ids.isEmpty else { return }
        Self.animated { session.perform { library.move(ids, to: placement, undo: undo) } }
    }

    // MARK: Suggestions

    func acceptAllSuggestions() {
        let ids = content.suggested.map(\.id)
        Self.animated { group("Add To-Dos") {
            for id in ids { library.accept(id, undo: undo) }
        } }
    }

    // MARK: Drag and drop

    /// To-dos dropped into a section at `index` (counted among the section's rows as shown). See `ListSession.drop`.
    @discardableResult
    func drop(_ ids: [UUID], into kind: ListSection.Kind, at index: Int?) -> Bool {
        guard !isSearching, session.drop(ids, into: kind, at: index) else { return false }
        selection = Set(ids.filter { library.snapshot.todo($0) != nil })
        return true
    }

    /// To-dos dropped on a sidebar list: Today schedules them, a project moves them there, the Logbook completes them.
    @discardableResult
    func drop(_ ids: [UUID], onSidebar target: ListID) -> Bool {
        Self.animated { session.drop(ids, onSidebar: target) }
    }

    func dragPayload(for id: UUID) -> TodoDrag {
        let ids = selection.contains(id) ? orderedSelection : [id]
        let titles = ids.compactMap { library.snapshot.todo($0)?.title }
        return TodoDrag(ids: ids, text: titles.joined(separator: "\n"))
    }

    // MARK: Projects, areas, headings

    /// The area a new project goes in: the one shown, or the shown project's or folder's.
    private var currentArea: UUID? { library.snapshot.area(of: NotePlace(list)) }

    /// - Parameter area: nil for the one shown, or else the default area: every project is in one.
    func newProject(in area: UUID? = nil) {
        guard let id = session.perform({ library.addProject("New Project", area: area ?? currentArea ?? library.defaultArea, undo: undo) }) else { return }
        go(to: .project(id))
        renaming = RecordRef(.project, id)
    }

    func newArea() {
        guard let id = session.perform({ library.addArea("New Area", undo: undo) }) else { return }
        go(to: .area(id))
        renaming = RecordRef(.area, id)
    }

    /// - Parameter place: nil for the list shown, or else the default area.
    func newFolder(in place: NotePlace? = nil) {
        let here = NotePlace(list), place = place ?? (here.isInbox ? NotePlace(area: library.defaultArea) : here)
        guard let id = session.perform({ library.addFolder("New Folder", in: place, undo: undo) }) else { return }
        renameFolder(id)
    }

    /// Goes to a folder with the cursor in its name.
    func renameFolder(_ id: UUID) {
        go(to: .folder(id))
        renaming = RecordRef(.folder, id)
    }

    func menu(for folder: Folder, undo: UndoManager?) -> FolderMenu {
        FolderMenu(folder: folder, library: library, undo: undo) { self.newFolder(in: $0) } rename: { self.renameFolder(folder.id) }
            delete: { self.askToDeleteList(folder.ref) }
    }

    var canAddHeading: Bool { if case .project = list, !isSearching, noteEditor == nil { true } else { false } }

    func newHeading() {
        guard case .project(let p) = list,
              let id = session.perform({ library.addHeading("New Heading", project: p, undo: undo) }) else { return }
        renaming = RecordRef(.heading, id)
    }

    /// Completing a project: straight away when nothing's left, otherwise ask what to do with the rest.
    func completeProject(_ id: UUID) {
        followingSession { if !session.completeProject(id) { completingProject = id } }
    }

    func finishCompletingProject(cancelRemaining: Bool) {
        guard let id = completingProject else { return }
        completingProject = nil
        followingSession { session.completeProject(id, cancelRemaining: cancelRemaining) }
    }

    /// Something empty goes at once; it can be put back from the Trash.
    func askToDeleteList(_ ref: RecordRef) {
        saveEdits()
        if library.questionBeforeDeleting(ref) == nil { deleteList(ref) } else { deletingList = ref }
    }

    /// Deletes an area, project or folder and everything in it, to the Trash, or an area or folder alone.
    func deleteList(_ ref: RecordRef, keepingContents: Bool = false) {
        followingSession { session.deleteList(ref, keepingContents: keepingContents) }
    }

    /// Runs a session command that may leave the list shown (a completed or deleted project), and clears what
    /// belonged to the old list if it did.
    private func followingSession(_ body: () -> Void) {
        let old = list
        saveEdits()
        body()
        if list != old {
            searchText = ""
            leaveList()
        }
    }

    // MARK: Helpers

    private func group(_ action: String, _ body: () -> Void) {
        undo?.beginUndoGrouping()
        session.perform(body)
        undo?.endUndoGrouping()
        undo?.setActionName(action)
    }
}

extension FocusedValues {
    /// The key window's model, for the menus.
    @Entry var windowModel: WindowModel?
}

/// A card opening: which, when, and how tall its row was, which is where it starts growing from.
struct CardOpening: Equatable {
    var id: UUID
    var at: Date
    var rowHeight: CGFloat
}
