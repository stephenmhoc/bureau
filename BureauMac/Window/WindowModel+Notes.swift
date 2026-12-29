import AppKit
import BureauCore
import BureauKit

/// Notes in a window. In a list of notes the selected one is open beside the list; from any other list (a project's notes,
/// Today's pinned ones, a to-do's links) a note opens over the list, and Esc or Back returns to it.
extension WindowModel: NoteHost {
    private static let lastNoteKey = "notes.last"

    /// The column's notes, top to bottom.
    var orderedNotes: [Note] {
        guard list.isNotes else { return [] }
        return noteSections.flatMap(\.notes)
    }
    /// In the order chosen for the list, and with only the tag it's filtered by.
    var noteSections: [NoteSection] { library.noteSections(in: list, tag: activeNoteTag) }
    /// One no note has any more filters nothing.
    var activeNoteTag: String? { tagFilter.flatMap { tag in library.noteTags(in: list).first { $0.caseInsensitiveCompare(tag) == .orderedSame } } }
    var orderedNoteSelection: [UUID] { orderedNotes.map(\.id).filter(noteSelection.contains) }

    var shownEditor: NoteEditor? { isSearching ? foundEditor : noteEditor }

    /// Notes are what's in front: ⌘N makes one.
    var showsNotes: Bool { !isSearching && (list.isNotes || noteEditor != nil) }

    var noteTargets: [UUID] {
        if isSearching {
            let chosen = foundOrder.filter(selection.contains), notes = chosen.filter { library.snapshot.note($0) != nil }
            // With to-dos among them, commands are for those.
            return notes.count == chosen.count ? notes : []
        }
        return list.isNotes ? orderedNoteSelection : noteEditor.map { [$0.id] } ?? []
    }

    // MARK: Opening and leaving

    /// The selection changed: one note opens, several or none leave the page empty.
    func followNoteSelection() {
        guard list.isNotes else { return }
        showNote(noteSelection.count == 1 ? noteSelection.first : nil)
        if noteSelection.count == 1, let id = noteEditor?.id {
            lastNotes[list] = id
            if list == .notes { UserDefaults.standard.set(id.uuidString, forKey: Self.lastNoteKey) }
        }
    }

    /// A notes list was chosen: the note open there last time, or else the first.
    func openLastNote() {
        guard list.isNotes else { return }
        let ids = orderedNotes.map(\.id)
        let last = lastNotes[list] ?? (list == .notes ? UserDefaults.standard.string(forKey: Self.lastNoteKey).flatMap(UUID.init(uuidString:)) : nil)
        noteSelection = Set([last.flatMap { ids.contains($0) ? $0 : nil } ?? ids.first].compactMap { $0 })
    }

    private func showNote(_ id: UUID?) {
        guard id != noteEditor?.id else { return }
        closeNote()
        guard let id, let editor = editor(for: id) else { return }
        editor.session.opened()
        noteEditor = editor
        library.markRead(id)
    }

    // MARK: What a search found

    /// The selection changed in the results: a note opens beside them, at the words that were looked for.
    func followFound() {
        let id = isSearching && showsFound && selection.count == 1 ? selection.first.flatMap { library.snapshot.note($0)?.id } : nil
        guard id != foundEditor?.id else { return }
        // Written so it's no longer among them: it stays until I choose or look for something else.
        if selection.isEmpty, showsFound, let open = foundEditor?.id, !foundOrder.contains(open), foundFor == [searchText, searchScope.rawValue] { return }
        closeFound()
        guard let id, let editor = editor(for: id) else { return }
        editor.session.opened()
        foundEditor = editor
        foundFor = [searchText, searchScope.rawValue]
        editor.find(SearchWords(searchText))
        library.markRead(id)
    }

    /// Looking for something else, and it's among that too: to its place in there, unless I'm writing in it.
    func findAgain() {
        guard let editor = foundEditor, foundOrder.contains(editor.id) else { return }
        foundFor = [searchText, searchScope.rawValue]
        if !editor.isFocused { editor.find(SearchWords(searchText)) }
    }

    func closeFound() {
        guard let editor = foundEditor else { return }
        foundEditor = nil
        editor.flush()
        editor.session.close()
    }

    /// Deleted elsewhere, unless what was typed here brings it back.
    func leaveFoundIfGone() {
        guard let editor = foundEditor, library.snapshot.note(editor.id) == nil else { return }
        editor.flush()
        if library.snapshot.note(editor.id) == nil { closeFound() }
    }

    /// From the search field to the results, the first of them if none is chosen.
    func goToResults() -> Bool {
        guard isSearching, let first = foundOrder.first else { return false }
        if selection.isDisjoint(with: foundOrder) { selection = [first] }
        listFocusRequest += 1
        return true
    }

    /// Recent notes keep their page, so going back to one finds the same place and Undo.
    private func editor(for id: UUID) -> NoteEditor? {
        recentEditors.removeAll { library.snapshot.note($0.id) == nil }
        if let i = recentEditors.firstIndex(where: { $0.id == id }) {
            let editor = recentEditors.remove(at: i)
            recentEditors.append(editor)
            editor.pull()
            editor.showAsChosen()
            return editor
        }
        guard let session = library.noteSession(id) else { return nil }
        let editor = NoteEditor(session, in: library, app: app)
        editor.onEscape = { [weak self] in self?.leaveText() }
        editor.onOpenTodo = { [weak self] in self?.reveal($0) }
        editor.onOpenList = { [weak self] in self?.go(to: $0) }
        editor.onFollow = { [weak self] route, inNewWindow in
            guard let self else { return }
            if inNewWindow { OpenedLinks.inNewWindow(route, library) { self.follow(route) } } else { follow(route) }
        }
        editor.onShowHistory = { [weak self] in self?.showsNoteHistory = true }
        editor.undoManager = { [weak self] in self?.undo }
        recentEditors.append(editor)
        if recentEditors.count > 8 { recentEditors.removeFirst() }
        return editor
    }

    /// Saves the open note and puts it away. One left blank goes.
    func closeNote() {
        guard let editor = noteEditor else { return }
        noteEditor = nil
        editor.flush()
        editor.session.close()
    }

    /// Opens a note over the list shown, or selects it when that's a list of notes.
    /// - Parameter words: what a search found it by, to go to.
    func openNoteOverList(_ id: UUID, finding words: SearchWords? = nil) {
        guard library.snapshot.note(id) != nil else { return }
        if list.isNotes, !isSearching { return revealNote(id, finding: words) }
        saveEdits()
        expanded = nil
        popover = nil
        selection = []
        searchText = ""
        showNote(id)
        if let words { noteEditor?.find(words) }
    }

    /// Back to the list from a note opened over it.
    func leaveNote() {
        guard !list.isNotes, noteEditor != nil else { return }
        closeNote()
        listFocusRequest += 1
    }

    /// Shows a note in its area's notes, the journal, or for one in the Inbox over that.
    func revealNote(_ id: UUID, finding words: SearchWords? = nil) {
        guard let note = library.snapshot.note(id) else { return }
        guard let home: ListID = note.kind == .journal ? .journal : library.snapshot.areaID(of: note).map(ListID.areaNotes) ?? (note.inInbox ? nil : .notes) else {
            if isSearching || list.isNotes && !orderedNotes.contains(where: { $0.id == id }) { go(to: library.inboxOrHome) }
            if list.isNotes { noteSelection = [id] } else { openNoteOverList(id) }
            if let words, noteEditor?.id == id { noteEditor?.find(words) }
            return
        }
        if isSearching || !list.isNotes || !orderedNotes.contains(where: { $0.id == id }) {
            // Going there opens the last one read, which must be this one: opening a journal entry marks it read.
            lastNotes[home] = id
            // It may be only the filter that hides it.
            tagFilter = nil
            go(to: home)
        }
        noteSelection = [id]
        if let words, noteEditor?.id == id { noteEditor?.find(words) }
    }

    /// Esc in the text: to the column, or back to the list the note was opened over.
    private func leaveText() {
        if isSearching { listFocusRequest += 1 } else if list.isNotes { noteListFocusRequest += 1 } else { leaveNote() }
    }

    /// The open note was deleted: on another device, in another window, or by undoing. What was typed here and not saved
    /// yet brings it back, as writing in a deleted note does everywhere; otherwise it closes, with none opened in its place,
    /// so the next key doesn't go into another note.
    var openNoteIsGone: Bool { noteEditor.map { library.snapshot.note($0.id) == nil } ?? false }

    func leaveNoteIfGone() {
        guard openNoteIsGone, let editor = noteEditor else { return }
        editor.flush()
        guard openNoteIsGone else { return }
        if list.isNotes { noteSelection = noteSelection.filter { library.snapshot.note($0) != nil } } else { leaveNote() }
    }

    // MARK: Commands

    /// A new note, in the area or project shown or else the Inbox, with the cursor in its title. In a blog it's a post.
    func newNote() {
        saveEdits()
        let isBlog = if case .areaBlog = list { true } else { false }
        // One just made and still blank is as good as another.
        if let editor = noteEditor, editor.isEditable, editor.session.title.isEmpty, editor.session.text.isEmpty { return editor.focus() }
        // In a list filtered by a tag it gets it, or it would vanish at once.
        let tags = list.isNotes && list != .journal ? activeNoteTag.map { [$0] } ?? [] : []
        guard let id = session.perform({ library.addNote(tags: tags, in: NotePlace(list), isPost: isBlog) }) else { return }
        wantsNoteFocus = true
        openNoteOverList(id)
        noteEditor?.focus()
        Task { wantsNoteFocus = false }
    }

    func deleteNotes(_ ids: [UUID]) {
        let ids = ids.filter { library.snapshot.note($0) != nil }
        guard !ids.isEmpty else { return }
        if let id = noteEditor?.id, ids.contains(id) { noteEditor?.flush() }
        if let id = foundEditor?.id, ids.contains(id) { foundEditor?.flush() }
        let all = orderedNotes.map(\.id), last = all.lastIndex(where: ids.contains)
        let next = last.flatMap { i in all[(i + 1)...].first { !ids.contains($0) } ?? all[..<i].last { !ids.contains($0) } }
        Self.animated { session.perform { library.deleteNotes(ids, undo: undo) } }
        if list.isNotes {
            // Deleting others leaves the open one alone.
            if !noteSelection.isDisjoint(with: ids) { noteSelection = noteSelection.subtracting(ids).isEmpty ? Set([next].compactMap { $0 }) : noteSelection.subtracting(ids) }
        } else if openNoteIsGone {
            leaveNote()
        }
    }

    /// ⇧⌘M on notes: the picker, by the open note or over several.
    func moveNotes() {
        guard !pinnable.isEmpty else { return }
        if noteTargets.count == 1, let shownEditor { shownEditor.isMoving = true } else { isMovingNotes = true }
    }

    /// ⇧⌘T on notes, likewise.
    func tagNotes() { tagNotes(pinnable.map(\.id)) }

    func tagNotes(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        if let shownEditor, ids == [shownEditor.id] { shownEditor.isTagging = true } else { taggingNotes = ids }
    }

    /// ⌘C in the column: the notes' text, for anywhere else.
    func copyNotes(to board: NSPasteboard = .general) {
        shownEditor?.flush()
        let notes = noteTargets.compactMap { library.snapshot.note($0) }
        guard !notes.isEmpty else { return }
        let blocks = notes.flatMap { ($0.title.isEmpty ? [] : [RichText.Block(.heading(1), [RichText.Run($0.title)])]) + RichText(markdown: $0.body).blocks }
        func text(_ title: (String) -> String) -> String { notes.map { [$0.title.isEmpty ? "" : title($0.title), $0.body].filter { !$0.isEmpty }.joined(separator: "\n\n") }.joined(separator: "\n\n") }
        // Pasted in a note, a title is still one.
        board.setMarkdown(text { RichText([RichText.Block(.heading(1), [RichText.Run($0)])]).markdown() }, plain: text { $0 }, html: RichText(blocks).html())
    }

    /// Notes dropped on a list in the sidebar: an area, one of its lists or a project takes them, its blog makes posts of
    /// them, the Inbox takes them out of theirs, and the Trash deletes them.
    func dropNotes(_ ids: [UUID], onSidebar target: ListID) -> Bool {
        let notes = ids.compactMap { library.snapshot.note($0) }
        guard !notes.isEmpty else { return false }
        switch target {
        case .trash: deleteNotes(notes.map(\.id))
        case .area, .areaTodos, .areaNotes, .areaBlog, .project, .inbox:
            let mine = notes.filter { $0.kind != .journal }.map(\.id)
            guard !mine.isEmpty else { return false }
            Self.animated { session.perform {
                guard case .areaBlog(let area) = target else { return library.moveNotes(mine, to: NotePlace(target), undo: undo) }
                undo?.beginUndoGrouping()
                defer { undo?.endUndoGrouping(); undo?.setActionName("Add to Blog") }
                // One in a project of this area is in its blog where it is.
                library.moveNotes(mine.filter { id in library.snapshot.note(id).map { library.snapshot.areaID(of: $0) != area } ?? false }, to: NotePlace(target), undo: undo)
                library.setPost(mine, true, undo: undo)
            } }
        default: return false
        }
        return true
    }
}
