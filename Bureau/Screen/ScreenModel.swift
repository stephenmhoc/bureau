import BureauCore
import BureauKit
import Foundation
import Observation
import SwiftUI

/// A new to-do being typed, before it exists. It becomes a record only once it has something in it.
struct TodoDraft: Equatable {
    var placement: TodoPlacement
    var section: ListSection.Kind
    /// Shown just below this to-do, or at the section's start or end.
    var spot: Spot = .end
    var title = ""
    var notes = ""

    enum Spot: Equatable {
        case start, end
        case after(UUID)
    }
}

/// A picker about to-dos: a sheet on the iPhone, a popover on the iPad.
struct EditorRequest: Identifiable, Equatable {
    enum Kind: Hashable { case when, deadline, move, tags, repeatRule }
    let id = UUID()
    var kind: Kind
    var todos: [UUID]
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
            openTodo = nil
            stopSelecting()
            if let shown { session.list = shown }
        }
    }

    /// The to-do open as a card in the list.
    private(set) var openTodo: UUID?
    private(set) var draft: TodoDraft?
    /// The new to-do as a link filled it in, to tell it from one I've typed in since.
    @ObservationIgnored var filledDraft: TodoDraft?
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
    /// Where what's being dragged (the add button or to-dos) would go if let go now.
    var insertion: Insertion?
    /// The to-dos picked up in this window, shown faintly where they were.
    var lifted: Set<UUID> = []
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

    var content: ListContent { session.content }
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
        if session.list != shown || !shown.exists(in: library.snapshot) {
            let next = session.list != shown && session.list.exists(in: library.snapshot) ? session.list : .today
            self.shown = isCompact ? nil : next
        }
    }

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

    func open(_ id: UUID) {
        guard library.snapshot.todo(id).map({ $0.state != .suggested }) ?? false else { return }
        commitDraft()
        stopSelecting()
        withAnimation(cardAnimation) { openTodo = id }
    }

    func close() {
        withAnimation(cardAnimation) {
            commitDraft(confirmed: true)
            openTodo = nil
        }
    }

    private var cardAnimation: Animation? { Motion.card(reduce: UIAccessibility.isReduceMotionEnabled) }

    // MARK: New to-dos

    /// A new to-do in the list shown, or in the Inbox where a list can't take one.
    func newTodo() {
        if shown == nil || session.defaultPlacement == nil { go(to: .inbox) }
        guard let d = session.defaultPlacement else { return }
        start(TodoDraft(placement: d.placement, section: d.section))
    }

    func newTodo(below id: UUID) {
        guard let t = library.snapshot.todo(id), session.defaultPlacement != nil else { return }
        let p = session.placement(beside: t)
        start(TodoDraft(placement: p.placement, section: p.section, spot: .after(id)))
    }

    /// Where the add button was let go.
    func newTodo(at place: Insertion) {
        if case .after(let id) = place.spot { newTodo(below: id); return }
        guard let first = content.sections.first(where: { $0.kind == place.section })?.todos.first else { newTodo(); return }
        let p = session.placement(beside: first)
        start(TodoDraft(placement: p.placement, section: p.section, spot: .start))
    }

    private func start(_ new: TodoDraft) {
        commitDraft()
        stopSelecting()
        withAnimation(cardAnimation) {
            openTodo = nil
            draft = new
        }
    }

    func updateDraft(_ change: (inout TodoDraft) -> Void) {
        guard var d = draft else { return }
        change(&d)
        draft = d
    }

    /// Saves the new to-do if it has anything in it. Returns its id.
    @discardableResult
    func commitDraft(confirmed: Bool = false) -> UUID? {
        guard let d = draft else { return nil }
        let filled = filledDraft
        (draft, filledDraft) = (nil, nil)
        // Any page can open a link that fills one in. Untouched, only finishing it here saves it, not going elsewhere,
        // which another link can do too.
        if !confirmed, let filled, d.title == filled.title, d.notes == filled.notes { return nil }
        let title = d.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = d.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty || !notes.isEmpty else { return nil }
        let after: UUID? = if case .after(let id) = d.spot { id } else { nil }
        return Self.animated {
            let id = session.add([title], at: d.placement, after: after, section: d.section, notes: notes).first
            if d.spot == .start, let id { session.drop([id], into: d.section, at: 0) }
            return id
        }
    }

    func discardDraft() { withAnimation(cardAnimation) { draft = nil } }

    // MARK: Selecting

    func select(_ id: UUID) {
        if !isSelecting {
            commitDraft()
            withAnimation(cardAnimation) {
                openTodo = nil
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
        let ids = ids ?? targets
        guard !ids.isEmpty else { return }
        editor = EditorRequest(kind: kind, todos: ids)
    }

    func toggleDone(_ id: UUID) { Self.animated { session.toggleDone(id) } }

    func complete(_ ids: [UUID], canceled: Bool = false) {
        Self.animated { session.complete(ids, canceled: canceled) }
        finished(with: ids)
    }

    func delete(_ ids: [UUID]) {
        Self.animated { session.delete(ids) }
        finished(with: ids)
    }

    func duplicate(_ ids: [UUID]) { Self.animated { _ = session.duplicate(ids) } }

    func setWhen(_ ids: [UUID], _ when: WhenChoice?) {
        Self.animated { session.perform { library.setWhen(ids, when, undo: undo) } }
        finished(with: ids)
    }

    /// Straight away when nothing's left in it, otherwise it asks what to do with the rest.
    func completeProject(_ id: UUID) {
        if !Self.animated({ session.completeProject(id) }) { completingProject = id }
    }

    func finishCompletingProject(cancelRemaining: Bool) {
        guard let id = completingProject else { return }
        completingProject = nil
        Self.animated { session.completeProject(id, cancelRemaining: cancelRemaining) }
    }

    /// Nothing's held any more.
    func putDown() {
        if !lifted.isEmpty { withAnimation(.easeOut(duration: 0.25)) { lifted = [] } }
    }

    /// After a command, the to-dos it was about are closed and no longer selected.
    func finished(with ids: [UUID]) {
        if let openTodo, ids.contains(openTodo), !content.allTodos.contains(where: { $0.id == openTodo }) { self.openTodo = nil }
        if isSelecting { stopSelecting() }
    }

    @discardableResult
    func drop(_ ids: [UUID], into section: ListSection.Kind, at index: Int?) -> Bool {
        defer { stopSelecting(); putDown() }
        return Self.animated { session.drop(ids, into: section, at: index) }
    }

    @discardableResult
    func drop(_ ids: [UUID], onto list: ListID) -> Bool {
        defer { stopSelecting(); putDown() }
        return Self.animated { session.drop(ids, onSidebar: list) }
    }
}
