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
            commitDraft()
            closeCard()
            stopSelecting()
            if let shown { session.list = shown }
        }
    }

    /// The to-do open as a card in the list, with what's being typed in it.
    private(set) var card: CardEditor?
    var openTodo: UUID? { card?.id }
    /// Where the card was opened, which it keeps until it closes.
    private var cardSpot: CardSpot?
    private(set) var draft: TodoDraft?
    private(set) var isSelecting = false
    var selection: Set<UUID> = []
    var editor: EditorRequest?
    var isSearching = false
    /// An area or project whose title should take focus, just after it was made.
    var renaming: RecordRef?
    /// Asks before completing a project that still has open to-dos.
    var completingProject: UUID?

    /// Where each row is on screen, for dropping the add button between two of them.
    @ObservationIgnored var rowFrames: [UUID: CGRect] = [:]
    /// Where the open card and its chips are on screen, for pickers to point at. nil is the card itself.
    @ObservationIgnored var cardFrames: [EditorRequest.Kind?: CGRect] = [:]
    /// Where the add button would put a to-do if let go now.
    var insertion: Insertion?

    struct Insertion: Equatable {
        var section: ListSection.Kind
        var spot: TodoDraft.Spot
        /// The line's place, in the window.
        var y: CGFloat
    }

    var undo: UndoManager? {
        get { session.undo }
        set { session.undo = newValue }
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

    /// The list as shown, with the open card where it was opened.
    var content: ListContent {
        guard let openTodo, let cardSpot, let todo = library.snapshot.todo(openTodo) else { return session.content }
        return cardSpot.placing(todo, in: session.content)
    }
    var isEditing: Bool { openTodo != nil || draft != nil }

    // MARK: Getting around

    func go(to list: ListID) {
        isSearching = false
        shown = list
    }

    /// Shows a to-do in its own list, open.
    func reveal(_ id: UUID) {
        guard let home = session.home(of: id) else { return }
        go(to: home)
        open(id)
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
            if typing { card?.focus = .title }
        }
    }

    func close() {
        withAnimation(cardAnimation) {
            commitDraft()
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
    func flushEdits() { _ = card?.save() }

    /// Saves everything being typed, for when the app may not come back. A new to-do becomes a real one, still open.
    func saveEdits() {
        flushEdits()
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
        case .someday: .someday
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
    func commitDraft() -> UUID? {
        guard let d = draft else { return nil }
        if editor?.isDraft ?? false { editor = nil }
        guard !d.isEmpty else { draft = nil; d.forgetBackup(); return nil }
        return Self.animated {
            // One that couldn't be made stays open, so its text isn't lost.
            guard let id = make(d) else { return nil }
            draft = nil
            d.forgetBackup()
            return id
        }
    }

    // MARK: Selecting

    func select(_ id: UUID) {
        if !isSelecting {
            commitDraft()
            guard draft == nil else { return }
            withAnimation(cardAnimation) {
                guard closeCard() else { return }
                isSelecting = true
            }
        }
        selection.formSymmetricDifference([id])
        if selection.isEmpty { stopSelecting() }
    }

    func startSelecting() {
        close()
        withAnimation(cardAnimation) { isSelecting = true }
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

    /// After a command, nothing is selected any more, and a deleted to-do's card is closed.
    func finished(with ids: [UUID]) {
        if let openTodo, library.snapshot.todo(openTodo) == nil { close() }
        if isSelecting { stopSelecting() }
    }

    @discardableResult
    func drop(_ ids: [UUID], into section: ListSection.Kind, at index: Int?) -> Bool {
        flushEdits()
        defer { stopSelecting() }
        return Self.animated { session.drop(ids, into: section, at: index) }
    }

    @discardableResult
    func drop(_ ids: [UUID], onto list: ListID) -> Bool {
        flushEdits()
        defer { stopSelecting() }
        return Self.animated { session.drop(ids, onSidebar: list) }
    }
}
