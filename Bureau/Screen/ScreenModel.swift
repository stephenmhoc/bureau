import BureauCore
import BureauKit
import Foundation
import Observation
import SwiftUI

/// A picker about to-dos: a sheet on the iPhone, a popover on the iPad.
struct EditorRequest: Identifiable, Equatable {
    enum Kind: Hashable { case when, deadline, move, tags, repeatRule }
    let id = UUID()
    var kind: Kind
    var todos: [UUID]
    /// About the new to-do being typed, which has no id yet.
    var isDraft = false
}

/// One window's state on the iPhone or iPad: which list is shown, what's open or selected, and the commands the
/// screen, the menus and the keyboard share. The rules behind them live in BureauKit's `ListSession`, as on the Mac.
@MainActor
@Observable
final class ScreenModel {
    let library: Library
    let session: ListSession

    /// The list on screen. nil is the Lists screen on an iPhone, where the list has been popped.
    var shown: ListID? {
        didSet {
            guard shown != oldValue else { return }
            closeNote()
            noteTag = nil
            commitDraft()
            closeCard()
            stopSelecting()
            guard let shown else { return }
            // On arriving, as it's still on its way out when it's left.
            if oldValue == nil { session.showsRest = false }
            session.list = shown
        }
    }

    /// On an iPhone, the lists the one shown was opened from, still under it: an area and the folders on the way to this one.
    private(set) var listTrail: [ListID] = []

    /// The to-do open as a card in the list, with what's being typed in it.
    private(set) var card: CardEditor?
    var openTodo: UUID? { card?.id }
    /// Where the card was opened, which it keeps until it closes.
    private var cardSpot: CardSpot?
    private(set) var draft: TodoDraft?
    /// The note open over the list, or beside it on a wide iPad.
    private(set) var note: NoteEditor?
    /// The notes it was reached from by links, still open under it: Back goes through them.
    private(set) var trail: [NoteEditor] = []
    var noteStack: [NoteEditor] { trail + [note].compactMap(\.self) }
    /// Why a link that was followed went nowhere, until it's been read.
    var missingLink: String?
    /// Whether the notes have room to show their list and the open one together.
    @ObservationIgnored var showsNotesBeside = false
    var noteRequest: NoteRequest?
    /// A note on its way out of Bureau.
    var noteShare: NoteShare?
    /// The tag a list of notes is filtered by. See `activeNoteTag`.
    var noteTag: String?
    private(set) var isSelecting = false
    var selection: Set<UUID> = []
    var editor: EditorRequest?
    var isSearching = false
    /// An area or project whose title should take focus, just after it was made.
    var renaming: RecordRef?
    /// Asks before completing a project that still has open to-dos.
    var completingProject: UUID?

    /// Where each row is on screen, for dropping the add button between two of them.
    @ObservationIgnored private(set) var rowFrames: [UUID: CGRect] = [:]
    @ObservationIgnored private var frameOwners: [UUID: UUID] = [:]
    /// Where the finger last was with something held, and whether it's the add button: the list can move under it.
    @ObservationIgnored var held: (point: CGPoint, addsTodo: Bool)?
    /// Keeps a drag's delegate until it ends, though the list it began in may have gone by then.
    @ObservationIgnored var rowDrag: AnyObject?
    /// Where the open card and its chips are on screen, for pickers to point at. nil is the card itself.
    @ObservationIgnored var cardFrames: [EditorRequest.Kind?: CGRect] = [:]
    /// Where what's being dragged (the add button or to-dos) would go if let go now.
    var insertion: Insertion?
    /// Where the line for the rest of Today is, for what's dragged onto it.
    @ObservationIgnored var restFrame: CGRect?
    /// The to-dos picked up in this window, shown faintly where they were.
    var lifted: Set<UUID> = []
    /// Rows on their way past others to another place in the list, which they go over.
    private(set) var moving: Set<UUID> = []
    @ObservationIgnored private var moves = 0
    /// Which way the list should scroll under a drag held near its top or bottom.
    var autoscroll = 0
    /// The list's visible part, and the add button, in the window.
    @ObservationIgnored var listFrame: CGRect = .zero
    @ObservationIgnored var addButtonFrame: CGRect = .zero
    /// The iPad's sidebar, when it's over the list instead of beside it.
    var showsSidebar = false
    @ObservationIgnored private var slide: (start: UUID, base: Set<UUID>, adds: Bool)?

    struct Insertion: Equatable {
        var section: ListSection.Kind
        var spot: TodoDraft.Spot
        /// The line's place, in the window.
        var y: CGFloat
        /// The rows either side, which make a little room.
        var above: UUID?
        var below: UUID?
        /// On the line for the rest of Today, rather than between rows.
        var isOnRest = false
    }

    var undo: UndoManager? {
        get { session.undo }
        set { session.undo = newValue; UndoTimes.follow(newValue) }
    }

    init(library: Library, list: ListID? = .today) {
        self.library = library
        session = ListSession(library: library, list: list ?? .today)
        shown = list
        session.animating = { body in Self.animated(body) }
    }

    /// Runs a change that moves, adds or removes rows, so they slide into place. Reduce Motion turns it off.
    static func animated<T>(_ body: () -> T) -> T {
        withAnimation(Motion.rows(reduce: UIAccessibility.isReduceMotionEnabled)) { body() }
    }

    /// Runs a change that takes `ids` past other rows. They stay solid and on top until they're there.
    func move(_ ids: [UUID], _ animation: Animation? = Motion.rows(reduce: UIAccessibility.isReduceMotionEnabled), _ body: () -> Void) {
        moving.formUnion(ids)
        moves += 1
        let this = moves
        withAnimation(animation, completionCriteria: .logicallyComplete, body) { [self] in
            // Unless others have set off since.
            if moves == this, !moving.isEmpty { withAnimation(.easeOut(duration: 0.12)) { moving = [] } }
        }
    }

    /// The list as shown: Today with what isn't in Focus folded away, and the open card where it was opened.
    var content: ListContent { session.folded(unfolded, keeping: openTodo) }

    /// The whole list, with the open card where it was opened.
    private var unfolded: ListContent {
        guard let openTodo, let cardSpot, let todo = library.snapshot.todo(openTodo) else { return session.content }
        return cardSpot.placing(todo, in: session.content)
    }
    var isEditing: Bool { openTodo != nil || draft != nil }

    /// A to-do moving between sections has two rows for a moment, and the one leaving mustn't take the other's frame.
    func setFrame(_ frame: CGRect, of id: UUID, from row: UUID) { (rowFrames[id], frameOwners[id]) = (frame, row) }

    func removeFrame(of id: UUID, from row: UUID) {
        if frameOwners[id] == row { (rowFrames[id], frameOwners[id]) = (nil, nil) }
    }

    // MARK: Getting around

    /// The list shown was finished or deleted, here or elsewhere: goes to the one the session went to, or on an iPhone
    /// back to the lists.
    func followSession(isCompact: Bool) {
        guard let shown else { return }
        if session.list != shown || !shown.exists(in: library) {
            let next = session.list != shown && session.list.exists(in: library) ? session.list : .today
            if isCompact { leaveList() } else {
                listTrail = listTrail.lastIndex(of: next).map { Array(listTrail[..<$0]) } ?? []
                self.shown = next
            }
        }
    }

    func go(to list: ListID) {
        isSearching = false
        // It was over that list.
        if shown == list, !showsNotesBeside { closeNote() }
        listTrail = []
        shown = list
    }

    /// Opens a folder from the list it's a row in, which is where Back goes.
    func openFolder(_ id: UUID) {
        guard shown != .folder(id) else { return }
        if let shown { listTrail.append(shown) }
        shown = .folder(id)
    }

    /// Back on an iPhone: to the list this one was opened from, or to all the lists.
    /// - Parameter depth: how many lists are left under the one shown.
    func leaveList(to depth: Int? = nil) {
        let left = listTrail.prefix(depth.map { $0 + 1 } ?? listTrail.count)
        let next = left.lastIndex { $0.exists(in: library) }
        listTrail = next.map { Array(left[..<$0]) } ?? []
        shown = next.map { left[$0] }
    }

    /// What Back says from a list: the one shown, or one under it, which shows as the one over it is swiped away.
    func backTitle(from list: ListID?) -> String {
        let under = list.flatMap(listTrail.firstIndex).map { listTrail[..<$0] } ?? listTrail[...]
        return under.last.map { $0.partTitle ?? $0.title(in: library.snapshot) } ?? "Lists"
    }

    // MARK: Deleting a list

    /// An area, project or folder to delete once the question about what's in it is answered.
    var deletingList: RecordRef?

    /// Something empty goes at once; it can be put back from the Trash.
    func askToDeleteList(_ ref: RecordRef) {
        // What's typed counts, and is saved before what it's in goes.
        flushEdits()
        if library.questionBeforeDeleting(ref) == nil { deleteList(ref) } else { deletingList = ref }
    }

    func deleteList(_ ref: RecordRef, keepingContents: Bool = false) {
        flushEdits()
        Self.animated { session.deleteList(ref, keepingContents: keepingContents) }
    }

    // MARK: The open note

    /// Opens a note over the list shown, or beside it. A new one starts with the cursor in its title.
    /// - Parameter words: what a search found it by, to go to.
    func openNote(_ id: UUID, isNew: Bool = false, finding words: SearchWords? = nil) {
        if note?.id == id, let words { note?.find(words) }
        guard note?.id != id, let n = library.snapshot.note(id), let session = library.noteSession(id) else { return }
        if shown == nil { shown = n.kind == .journal ? .journal : .notes }
        commitDraft()
        stopSelecting()
        withAnimation(cardAnimation) { _ = closeCard() }
        let last = trail + [note].compactMap(\.self)
        trail = []
        let editor = editor(session, n)
        for e in last { e.close() }
        library.markRead(id)
        if isNew { editor.startEditing() } else if let words { editor.find(words) } else { editor.arrive() }
    }

    private func editor(_ session: NoteSession, _ n: Note) -> NoteEditor {
        let editor = NoteEditor(session, isJournal: n.kind == .journal, in: library)
        editor.linker = NoteLinker(editor, library) { [weak self] in self?.undo }
        note = editor
        return editor
    }

    /// Follows a link in the open note to another, over it, so that Back returns to the same place in this one.
    func openLinked(_ id: UUID) {
        guard let from = note else { return openNote(id) }
        guard from.id != id, let n = library.snapshot.note(id), let session = library.noteSession(id) else { return }
        from.stopEditing()
        from.session.save()
        trail.append(from)
        editor(session, n).arrive()
        library.markRead(id)
    }

    /// Back: to the note a link was followed from, or to the list.
    /// - Parameter depth: how many notes are left under the one shown, for going back several at once.
    func leaveNote(to depth: Int? = nil) {
        guard !trail.isEmpty, let note else { return closeNote() }
        let depth = min(depth ?? trail.count - 1, trail.count - 1), left = trail[(depth + 1)...] + [note]
        self.note = trail[depth]
        trail.removeSubrange(depth...)
        Self.animated { for e in left { e.close() } }
    }

    func closeNote() {
        guard let note else { return }
        let left = trail + [note]
        (self.note, trail) = (nil, [])
        Self.animated { for e in left { e.close() } }
    }

    /// What Back says from a note: where it goes.
    var noteBackTitle: String { noteBackTitle(from: trail.count) }

    /// - Parameter depth: how many notes are under it.
    func noteBackTitle(from depth: Int) -> String {
        if depth > 0, trail.indices.contains(depth - 1) { return library.snapshot.note(trail[depth - 1].id)?.displayTitle ?? "Note" }
        guard let shown, shown != .notes else { return "Notes" }
        return shown.title(in: library.snapshot)
    }

    /// Shows a to-do in its own list, open.
    func reveal(_ id: UUID, then opened: @escaping () -> Void = {}) {
        guard let home = session.home(of: id) else { return }
        let isThere = shown == home
        go(to: home)
        if isThere { open(id); return opened() }
        // Once the list is up: rows drawn in the same turn as their card opens can miss that it did, and stay closed.
        Task {
            try? await Task.sleep(for: .milliseconds(50))
            guard shown == home else { return }
            open(id)
            opened()
        }
    }

    // MARK: Opening a to-do

    /// Opens a to-do's card. `typing` puts the cursor in its title, for opening from a keyboard.
    func open(_ id: UUID, typing: Bool = false) {
        guard let todo = library.snapshot.todo(id), todo.state != .suggested, openTodo != id else { return }
        commitDraft()
        guard draft == nil else { return }
        stopSelecting()
        withAnimation(cardAnimation) {
            guard closeCard() else { return }
            // A new to-do can belong in another list, with nowhere to show its card here.
            guard let spot = CardSpot(of: id, in: session.content) else { return }
            cardSpot = spot
            card = CardEditor(todo, session: session)
            // A question is what it was opened for: all that's left is to type.
            if todo.isAsking { card?.focus = .reply } else if typing { card?.focus = .title }
        }
    }

    /// - Parameter confirmed: Return or a button, not a tap outside: only that saves a to-do a link filled in.
    func close(confirmed: Bool = false) {
        // First, or the keyboard goes in one frame along with the field it was for, instead of sliding away.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        // It goes to where it now belongs, if what was changed on it gave it another place.
        let goes = openTodo.map { ListLayoutKey(content) == ListLayoutKey(session.folded(session.content)) ? [] : [$0] } ?? []
        move(goes, cardAnimation) {
            commitDraft(confirmed: confirmed)
            closeCard()
        }
    }

    /// Saves and closes the open card. If its text can't be saved it stays open, so the text isn't lost.
    @discardableResult
    private func closeCard() -> Bool {
        guard let card else { return true }
        card.focus = nil
        guard card.save() else { return false }
        (self.card, cardSpot, cardFrames) = (nil, nil, [:])
        return true
    }

    /// Saves what's typed in the open card, so a command acts on the text on screen. Every command that reads or
    /// changes to-dos calls this first.
    func flushEdits() {
        _ = card?.save()
        note?.session.save()
        note?.keepReadingPlace()
    }

    /// Saves everything being typed, for when the app may not come back. A new to-do becomes a real one, still open.
    func saveEdits() {
        flushEdits()
        library.saveNotes()
        // One a link filled in waits to be finished here.
        if draft?.isAsFilled ?? false { return }
        if let id = commitDraft() { open(id, typing: true) }
    }

    /// The library changed: the open card takes in changes made elsewhere, and goes if its to-do was deleted.
    func followLibrary() {
        guard let card else { return }
        if library.snapshot.todo(card.id) == nil { close() } else { card.follow() }
    }

    private var cardAnimation: Animation? { Motion.card(reduce: UIAccessibility.isReduceMotionEnabled) }

    // MARK: New to-dos

    /// A new to-do in the list shown, or in the Inbox where a list can't take one.
    func newTodo() {
        if shown == nil || session.defaultPlacement == nil { go(to: .inbox) }
        guard let d = session.defaultPlacement else { return }
        start(d.placement, d.section)
    }

    /// The area I'm in, or the one of the project I'm in.
    var shownArea: UUID? { shown.flatMap { library.snapshot.area(of: NotePlace($0)) } }

    /// - Parameter area: nil for the one I'm in, or else the default area: every project is in one.
    func newProject(in area: UUID? = nil) {
        guard let id = library.addProject("", area: area ?? shownArea ?? library.defaultArea, undo: undo) else { return }
        renaming = RecordRef(.project, id)
        go(to: .project(id))
    }

    func newArea() {
        guard let id = library.addArea("", undo: undo) else { return }
        renaming = RecordRef(.area, id)
        go(to: .area(id))
    }

    /// - Parameter place: nil for the list I'm in, or else the default area.
    func newFolder(in place: NotePlace? = nil) {
        let here = shown.map(NotePlace.init) ?? NotePlace(), place = place ?? (here.isInbox ? NotePlace(area: library.defaultArea) : here)
        guard let id = library.addFolder("", in: place, undo: undo) else { return }
        renaming = RecordRef(.folder, id)
        // Over the list it's in when that's the one shown.
        if place == here, !here.isInbox { openFolder(id) } else { go(to: .folder(id)) }
    }

    /// Goes to a folder with the cursor in its name.
    func renameFolder(_ id: UUID) {
        renaming = RecordRef(.folder, id)
        guard shown != .folder(id) else { return }
        // From a row in the list shown it opens over that, and from the sidebar in its place.
        if let shown, let place = library.snapshot.folder(id)?.place, !place.isInbox, place == NotePlace(shown) { openFolder(id) } else { go(to: .folder(id)) }
    }

    func newTodo(below id: UUID) {
        guard let t = library.snapshot.todo(id), session.defaultPlacement != nil else { return }
        let p = session.placement(beside: t)
        start(p.placement, p.section, .after(id))
    }

    /// Where the add button was let go.
    func newTodo(at place: Insertion) {
        if case .after(let id) = place.spot { newTodo(below: id); return }
        guard let first = content.sections.first(where: { $0.kind == place.section })?.todos.first else { newTodo(); return }
        let p = session.placement(beside: first)
        start(p.placement, p.section, .start)
    }

    private func start(_ placement: TodoPlacement, _ section: ListSection.Kind, _ spot: TodoDraft.Spot = .end) {
        commitDraft()
        guard draft == nil else { return }
        stopSelecting()
        let when: ParsedWhen? = switch placement {
        case .today(let evening): ParsedWhen(library.today, evening: evening)
        case .day(let d): ParsedWhen(d)
        // Whatever group of Today it's in, it's for today.
        default: session.list == .today ? ParsedWhen(library.today) : nil
        }
        withAnimation(cardAnimation) {
            guard closeCard() else { return }
            cardFrames = [:]
            draft = TodoDraft(placement: placement, section: section, spot: spot, when: when)
        }
    }

    func updateDraft(_ change: (TodoDraft) -> Void) {
        if let draft { change(draft) }
    }

    /// Saves the new to-do if it has anything in it. Returns its id. If it couldn't be saved, `draft` is still there.
    @discardableResult
    func commitDraft(confirmed: Bool = false) -> UUID? {
        guard let d = draft else { return nil }
        if editor?.isDraft ?? false { editor = nil }
        // Any page can open a link that fills one in. Untouched, only finishing it here saves it, not going elsewhere,
        // which another link can do too.
        guard !d.isEmpty, confirmed || !d.isAsFilled else { draft = nil; d.forgetBackup(); return nil }
        return Self.animated {
            // One that couldn't be made stays open, so its text isn't lost.
            guard let id = make(d) else { return nil }
            draft = nil
            d.forgetBackup()
            // This device doesn't sync the Inbox, so it went to a list it does: follow it there.
            if shown == .inbox, let home = library.unfiledHome, session.home(of: id) == home { go(to: home) }
            return id
        }
    }

    // MARK: Selecting

    func select(_ id: UUID) {
        if !isSelecting {
            commitDraft()
            guard draft == nil else { return }
            // All of it in one change. With the to-do selected after the animation was begun, a row or the bar could be drawn
            // as it was before that, and stay so.
            withAnimation(cardAnimation) {
                guard closeCard() else { return }
                selection = [id]
                isSelecting = true
            }
            return
        }
        selection.formSymmetricDifference([id])
        if selection.isEmpty { stopSelecting() }
    }

    func startSelecting() {
        close()
        withAnimation(cardAnimation) { isSelecting = true }
    }

    /// Slides from one circle over others: they all become what the first one became.
    func slideSelection(to point: CGPoint, began: Bool) {
        if began { slide = nil }
        let order = content.allTodos.map(\.id)
        guard let id = order.first(where: { rowFrames[$0].map { $0.minY <= point.y && point.y < $0.maxY } ?? false }) else { return }
        // It can begin beside a row, on a heading say.
        if slide == nil { slide = (id, selection, !selection.contains(id)) }
        guard let slide, let a = order.firstIndex(of: slide.start), let b = order.firstIndex(of: id) else { return }
        let range = Set(order[min(a, b)...max(a, b)])
        let new = slide.adds ? slide.base.union(range) : slide.base.subtracting(range)
        if new != selection { selection = new }
    }

    func undoLast() {
        guard let undo, undo.canUndo else { return }
        Self.animated { undo.undo() }
    }

    /// Brings out the to-dos in Today that aren't in Focus, or folds them away.
    func toggleRest() {
        Self.animated { session.showsRest.toggle() }
        deselectHidden()
    }

    /// Nothing stays selected once it's folded away, or has left the list as what an agent finishes does.
    func deselectHidden() {
        guard isSelecting, !selection.isEmpty else { return }
        let shown = selection.intersection(content.allTodos.map(\.id))
        if shown != selection { selection = shown }
        if selection.isEmpty { stopSelecting() }
    }

    /// Dropped on the line for the rest of Today.
    func takeOutOfFocus(_ ids: [UUID]) {
        flushEdits()
        Self.animated { session.takeOutOfFocus(ids) }
        deselectHidden()
    }

    func selectAll() { selection = Set(content.allTodos.map(\.id)) }

    func stopSelecting() {
        guard isSelecting || !selection.isEmpty else { return }
        withAnimation(cardAnimation) {
            isSelecting = false
            selection = []
        }
    }

    /// The selection in screen order, or the open to-do.
    var targets: [UUID] {
        if let openTodo { return [openTodo] }
        return content.allTodos.map(\.id).filter(selection.contains)
    }

    /// What a drag from `id` carries: the whole selection when it's part of it.
    func dragPayload(for id: UUID) -> TodoDrag {
        let ids = selection.contains(id) ? targets : [id]
        return TodoDrag(ids: ids, text: ids.compactMap { library.snapshot.todo($0)?.title }.joined(separator: "\n"))
    }

    // MARK: Commands

    func edit(_ kind: EditorRequest.Kind, _ ids: [UUID]? = nil) {
        if ids == nil, let draft {
            draft.focusAfterPicker = draft.focus ?? .title
            editor = EditorRequest(kind: kind, todos: [], isDraft: true)
            return
        }
        let ids = ids ?? targets
        guard !ids.isEmpty else { return }
        flushEdits()
        if let card, ids == [card.id] { card.focusAfterPicker = card.focus }
        editor = EditorRequest(kind: kind, todos: ids)
    }

    func toggleDone(_ id: UUID) {
        flushEdits()
        Self.animated { session.toggleDone(id) }
    }

    func complete(_ ids: [UUID], canceled: Bool = false) {
        flushEdits()
        Self.animated { session.complete(ids, canceled: canceled) }
        finished(with: ids)
    }

    func delete(_ ids: [UUID]) {
        flushEdits()
        Self.animated { session.delete(ids) }
        finished(with: ids)
    }

    func duplicate(_ ids: [UUID]) {
        flushEdits()
        Self.animated { _ = session.duplicate(ids) }
    }

    /// Straight away when nothing's left in it, otherwise it asks what to do with the rest.
    func completeProject(_ id: UUID) {
        flushEdits()
        if !Self.animated({ session.completeProject(id) }) { completingProject = id }
    }

    func finishCompletingProject(_ id: UUID, cancelRemaining: Bool) {
        completingProject = nil
        Self.animated { session.completeProject(id, cancelRemaining: cancelRemaining) }
    }

    /// Nothing's held any more.
    func putDown() {
        if !lifted.isEmpty { withAnimation(.easeOut(duration: 0.2)) { lifted = [] } }
    }

    /// After a command, nothing is selected any more, and a deleted to-do's card is closed.
    func finished(with ids: [UUID]) {
        if let openTodo, library.snapshot.todo(openTodo) == nil { close() }
        if isSelecting { stopSelecting() }
    }

    @discardableResult
    func drop(_ ids: [UUID], into section: ListSection.Kind, at index: Int?) -> Bool {
        flushEdits()
        defer { stopSelecting(); putDown() }
        return Self.animated { session.drop(ids, into: section, at: index) }
    }

    @discardableResult
    func drop(_ ids: [UUID], onto list: ListID) -> Bool {
        flushEdits()
        defer { stopSelecting(); putDown() }
        return Self.animated { session.drop(ids, onSidebar: list) }
    }
}
