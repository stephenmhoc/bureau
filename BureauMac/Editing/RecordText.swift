import BureauCore
import BureauKit
import Foundation
import Observation

/// The text being typed for one record: a to-do's title, notes and checklist in its open card, or a project's or
/// area's in the list's header. The window's model owns it, not the view, so commands, closing and quitting can save
/// it whatever SwiftUI is doing.
///
/// It's saved shortly after typing stops, without an undo step; leaving a field, closing, or a command that acts on
/// the record ends the burst of typing and makes it one step. Undo inside the field meanwhile is the field's own.
///
/// Only what I changed is saved. A change made elsewhere meanwhile (on another device, by an agent) shows straight
/// away in a field with nothing unsaved in it, and never replaces what I'm typing.
@MainActor
@Observable
final class RecordText {
    enum Field: CaseIterable { case title, notes, checklist }

    struct Content: Equatable {
        var title = ""
        var notes = ""
        var checklist: [ChecklistItem] = []

        /// As it's saved: a one-line title, and no blank checklist items.
        fileprivate var clean: Content {
            Content(title: RecordText.oneLine(title).trimmingCharacters(in: .whitespaces), notes: notes,
                    checklist: checklist.filter { !RecordText.isBlank($0) })
        }
    }

    let ref: RecordRef
    /// What the fields show.
    var shown: Content {
        didSet { if shown != oldValue { scheduleSave() } }
    }
    /// What the record held when it was last read or saved, to tell my edits from its own changes.
    @ObservationIgnored private var saved: Content
    /// What undoing this burst of typing goes back to.
    @ObservationIgnored private var undoTo: Content
    /// How long after typing stops it's saved.
    @ObservationIgnored var saveDelay: Duration = .seconds(2)
    @ObservationIgnored private var pendingSave: Task<Void, Never>?
    @ObservationIgnored private let library: Library
    @ObservationIgnored private let undo: () -> UndoManager?

    init(_ ref: RecordRef, _ content: Content, library: Library, undo: @escaping () -> UndoManager?) {
        self.ref = ref
        self.library = library
        self.undo = undo
        shown = content
        saved = content
        undoTo = content
    }

    convenience init(_ todo: Todo, library: Library, undo: @escaping () -> UndoManager?) {
        self.init(todo.ref, Content(todo), library: library, undo: undo)
    }

    static func oneLine(_ title: String) -> String { title.split(whereSeparator: \.isNewline).joined(separator: " ") }

    private static func isBlank(_ item: ChecklistItem) -> Bool { item.title.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Nil once the record is gone.
    static func content(of ref: RecordRef, in s: LibrarySnapshot) -> Content? {
        switch ref.type {
        case .todo: s.todo(ref.id).map { Content($0) }
        case .project: s.project(ref.id).map { Content(title: oneLine($0.title), notes: $0.notes) }
        case .area: s.homeTitle(project: nil, area: ref.id).map { Content(title: oneLine($0)) }
        case .folder: s.folder(ref.id).map { Content(title: oneLine($0.title)) }
        default: nil
        }
    }

    /// Takes in what changed in the record since it was last read. Call it when the library changes.
    func follow() {
        guard let now = Self.content(of: ref, in: library.snapshot), now != saved else { return }
        var next = shown
        if now.title != saved.title {
            if shown.clean.title == saved.title { next.title = now.title }
            undoTo.title = now.title
        }
        if now.notes != saved.notes {
            if shown.notes == saved.notes { next.notes = now.notes }
            undoTo.notes = now.notes
        }
        if now.checklist != saved.checklist {
            // A blank item just added counts as mine too.
            if shown.checklist == saved.checklist { next.checklist = now.checklist }
            undoTo.checklist = now.checklist
        }
        saved = now
        if next != shown { shown = next }
    }

    private func scheduleSave() {
        pendingSave?.cancel()
        let delay = saveDelay
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Saves what I changed, without ending the burst of typing.
    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        follow()
        guard Self.content(of: ref, in: library.snapshot) != nil else { return }
        let new = shown.clean
        // A title can't be typed away; `finish` puts it back.
        if new.title != saved.title, !new.title.isEmpty { write(.title, new, undo: nil) }
        if new.notes != saved.notes { write(.notes, new, undo: nil) }
        if new.checklist != saved.checklist { write(.checklist, new, undo: nil) }
        // Read back rather than assumed: anything that couldn't be saved stays unsaved.
        if let now = Self.content(of: ref, in: library.snapshot) { saved = now }
    }

    /// Whether something typed couldn't be saved, when it should have been: the record is there and it's different.
    var isUnsaved: Bool {
        let new = shown.clean
        return Self.content(of: ref, in: library.snapshot) != nil
            && (new.title != saved.title && !new.title.isEmpty || new.notes != saved.notes || new.checklist != saved.checklist)
    }

    /// Saves what I changed and ends the burst of typing in `fields`, as one undo step for each that changed.
    func finish(_ fields: [Field] = Field.allCases) {
        save()
        // As it was saved: without stray spaces, or the old one back if it was typed away.
        if fields.contains(.title), shown.clean.title.isEmpty || shown.clean.title == saved.title { shown.title = saved.title }
        for field in fields where !Self.same(field, saved, undoTo) {
            registerUndo(field, to: undoTo)
            switch field {
            case .title: undoTo.title = saved.title
            case .notes: undoTo.notes = saved.notes
            case .checklist: undoTo.checklist = saved.checklist
            }
        }
    }

    /// Takes away the blank checklist items, but not `kept`, which is being typed in.
    func dropBlankItems(except kept: UUID?) {
        shown.checklist.removeAll { Self.isBlank($0) && $0.id != kept }
    }

    private static func same(_ field: Field, _ a: Content, _ b: Content) -> Bool {
        switch field {
        case .title: a.title == b.title
        case .notes: a.notes == b.notes
        case .checklist: a.checklist == b.checklist
        }
    }

    private func write(_ field: Field, _ content: Content, undo: UndoManager?) {
        Self.write(field, content, to: ref, in: library, undo: undo)
    }

    private static func write(_ field: Field, _ content: Content, to ref: RecordRef, in library: Library, undo: UndoManager?) {
        switch field {
        case .title: library.rename(ref, content.title, undo: undo)
        case .notes:
            library.set(ref, ["notes": content.notes.isEmpty ? .null : .string(content.notes)], undo: undo, action: "Change Notes")
        case .checklist: library.setChecklist(ref.id, content.checklist, undo: undo)
        }
    }

    /// A step of its own, even when a command follows in the same event: undoing the command must not undo the typing.
    private func registerUndo(_ field: Field, to content: Content) {
        guard let undo = undo() else { return }
        let alone = undo.groupsByEvent && undo.groupingLevel == 0
        if alone { undo.groupsByEvent = false }
        defer { if alone { undo.groupsByEvent = true } }
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: library) { [ref] library in
            Self.write(field, content, to: ref, in: library, undo: undo)
        }
        undo.setActionName(field == .title ? "Rename" : field == .notes ? "Change Notes" : "Change Checklist")
        undo.endUndoGrouping()
    }
}

private extension RecordText.Content {
    init(_ todo: Todo) { self.init(title: RecordText.oneLine(todo.title), notes: todo.notes, checklist: todo.checklist) }
}
