import BureauCore
import BureauKit
import Foundation
import Observation
import SwiftUI

/// What's being typed in the open to-do. The window's model owns it, not the card, so scrolling the card away,
/// commands, leaving the list and the app going to the background can all save it, whatever SwiftUI is doing.
///
/// Only what I changed is saved. A change made elsewhere meanwhile (another device, an agent) shows straight away in a
/// field I haven't changed, and never replaces what I'm typing.
@Observable
final class CardEditor: CardEditing {
    let id: UUID
    var title: String { didSet { if title != oldValue { saveSoon() } } }
    var notes: String { didSet { if notes != oldValue { saveSoon() } } }
    var checklist: [ChecklistItem] { didSet { if checklist != oldValue { saveSoon() } } }
    /// What I'm answering the agent that has it. Not part of the to-do until it's sent.
    var reply: String { didSet { if reply != oldValue { AgentReplies[id] = reply == sent ? "" : reply } } }
    /// Whether there's a field for it when the agent isn't asking: to change an answer, or to say what's still to do.
    private(set) var isReplying = false
    /// The answer being changed, which is no draft until it differs.
    @ObservationIgnored private var sent = ""
    var focus: CardField?
    @ObservationIgnored var focusAfterPicker: CardField?

    /// The to-do as last read, to tell my edits from the record's own changes.
    @ObservationIgnored private var base: Todo
    @ObservationIgnored private let session: ListSession
    @ObservationIgnored private var pending: Task<Void, Never>?
    /// How long after typing stops it's saved.
    @ObservationIgnored var saveDelay: Duration = .seconds(2)

    init(_ todo: Todo, session: ListSession) {
        id = todo.id
        (title, notes, checklist, reply) = (todo.title, todo.notes, todo.checklist, AgentReplies[todo.id])
        base = todo
        self.session = session
        // One that couldn't be sent from a notification, or was left half typed.
        switch todo.work {
        case .answered, .done: isReplying = !reply.isEmpty
        default: break
        }
    }

    /// - Parameter text: what to start from, unless something was already being typed.
    func startReply(_ text: String = "") {
        if reply.isEmpty { (sent, reply) = (text, text) }
        withAnimation(EditMotion.rows) { isReplying = true; focus = .reply }
    }

    func sentReply() { withAnimation(EditMotion.rows) { (sent, reply, isReplying, focus) = ("", "", false, nil) } }

    private static func line(_ s: String) -> String {
        s.components(separatedBy: .newlines).joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    private var items: [ChecklistItem] { checklist.filter { !$0.isBlank } }

    /// Takes in what changed in the record since it was last read.
    func follow() {
        guard let now = session.library.snapshot.todo(id), now != base else { return }
        let was = base
        base = now
        if now.title != was.title, Self.line(title) == Self.line(was.title) { title = now.title }
        if now.notes != was.notes, notes == was.notes { notes = now.notes }
        if now.checklist != was.checklist { checklist = Self.merge(mine: checklist, was: was.checklist, now: now.checklist) }
        if case .item(let id) = focus, !checklist.contains(where: { $0.id == id }) { focus = nil }
    }

    /// Item by item, so an agent checking one off doesn't undo the one I'm adding, or the other way round. My order
    /// stands if I changed anything.
    static func merge(mine: [ChecklistItem], was: [ChecklistItem], now: [ChecklistItem]) -> [ChecklistItem] {
        if mine == was { return now }
        // An empty row waiting to be typed in isn't a change either: it goes back below the item it was under.
        if mine.filter({ !$0.isBlank }) == was {
            var out = now
            for (i, m) in mine.enumerated() where m.isBlank {
                let above = mine[..<i].last { a in out.contains { $0.id == a.id } }
                out.insert(m, at: above.flatMap { a in out.firstIndex { $0.id == a.id } }.map { $0 + 1 } ?? 0)
            }
            return out
        }
        let old = Dictionary(was.map { ($0.id, $0) }) { a, _ in a }, new = Dictionary(now.map { ($0.id, $0) }) { a, _ in a }
        var out = mine.compactMap { m -> ChecklistItem? in
            guard let o = old[m.id] else { return m }
            guard let n = new[m.id] else { return m == o ? nil : m }
            return ChecklistItem(id: m.id, title: m.title == o.title ? n.title : m.title, done: m.done == o.done ? n.done : m.done)
        }
        for (i, n) in now.enumerated() where old[n.id] == nil && !out.contains(where: { $0.id == n.id }) {
            let above = now[..<i].last { a in out.contains { $0.id == a.id } }
            out.insert(n, at: above.flatMap { a in out.firstIndex { $0.id == a.id } }.map { $0 + 1 } ?? 0)
        }
        return out
    }

    /// As BureauKit's own `ChecklistItem.value`, which isn't public. `Library.setChecklist` can't be used here: it does
    /// nothing for a to-do that's been deleted.
    private static func value(_ items: [ChecklistItem]) -> Value {
        items.isEmpty ? .null : .array(items.map { .object(["id": .ref($0.id), "title": .string($0.title), "done": .bool($0.done)]) })
    }

    private func saveSoon() {
        pending?.cancel()
        let delay = saveDelay
        pending = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func settled() { save() }

    /// Saves what I changed, as an undo step of its own. False if it couldn't be, when the text is still here.
    @discardableResult
    func save() -> Bool {
        pending?.cancel()
        pending = nil
        follow()
        var fields: Fields = [:]
        let newTitle = Self.line(title)
        if newTitle.isEmpty {
            // A title can't be typed away. It comes back once the cursor has left it.
            if focus != .title, title != base.title { title = base.title }
        } else if newTitle != Self.line(base.title) {
            fields["title"] = .string(newTitle)
        }
        if notes != base.notes { fields["notes"] = notes.isEmpty ? .null : .string(notes) }
        let textChanged = !fields.isEmpty, newItems = items
        if newItems != base.checklist { fields["checklist"] = Self.value(newItems) }
        guard !fields.isEmpty else { pending?.cancel(); return true }
        // A to-do deleted elsewhere takes the text with it to the Trash, rather than losing it.
        let library = session.library, undo = session.undo, ref = base.ref
        let failed = session.failed {
            undo.step(textChanged ? "Edit To-Do" : "Change Checklist") { library.set(ref, fields, undo: undo) }
        }
        if let now = library.snapshot.todo(id) { base = now }
        return !failed
    }
}

extension ListSession {
    /// Runs changes with their errors sent to this window, and says whether there were any.
    func failed(_ body: () -> Void) -> Bool {
        let before = lastError
        lastError = nil
        perform(body)
        defer { if lastError == nil { lastError = before } }
        return lastError != nil
    }
}

extension UndoManager? {
    /// Runs changes as one undo step, apart from anything else in the same event: undoing a command must not also undo
    /// the typing saved just before it.
    func step(_ name: String, _ body: () -> Void) {
        guard let undo = self else { body(); return }
        let alone = undo.groupsByEvent && undo.groupingLevel == 0
        if alone { undo.groupsByEvent = false }
        defer { if alone { undo.groupsByEvent = true } }
        undo.beginUndoGrouping()
        body()
        undo.setActionName(name)
        undo.endUndoGrouping()
    }
}
