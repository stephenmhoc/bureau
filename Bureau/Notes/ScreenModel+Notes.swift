import BureauCore
import BureauKit
import SwiftUI

/// A picker about notes: where they go, a to-do to link one to, or a site to publish one on.
struct NoteRequest: Identifiable, Equatable {
    enum Kind { case move, link, publish, tags }
    let id = UUID()
    var kind: Kind
    var notes: [UUID]
}

extension Palette {
    /// The journal's page, after dark.
    static let night = Color(hex: 0x17151F)
}

extension ScreenModel {
    var noteID: UUID? { note?.id }

    /// A list of notes as shown: in the order chosen for it, and with only the tag it's filtered by.
    func noteSections(in list: ListID) -> [NoteSection] { library.noteSections(in: list, tag: activeNoteTag) }

    /// One no note has any more filters nothing.
    var activeNoteTag: String? {
        guard let noteTag, let shown else { return nil }
        return library.noteTags(in: shown).first { $0.caseInsensitiveCompare(noteTag) == .orderedSame }
    }

    func editTags(ofNotes ids: [UUID]) { noteRequest = NoteRequest(kind: .tags, notes: ids) }

    /// A new note where I am: in the area or project shown, or else in none.
    func newNote() {
        let place = shown.map(NotePlace.init) ?? NotePlace()
        if place == NotePlace(), shown != .notes { go(to: .notes) }
        flushEdits()
        // In a list filtered by a tag it gets it, or it would vanish at once.
        let tags = shown == .notes || shown?.isFolder == true ? activeNoteTag.map { [$0] } ?? [] : []
        guard let id = Self.animated({ library.addNote(tags: tags, in: place, undo: undo) }) else { return }
        openNote(id, isNew: true)
    }

    /// Shows a note over the list I'm in, which is where Back goes.
    func reveal(note id: UUID, finding words: SearchWords? = nil) {
        guard let n = library.snapshot.note(id) else { return }
        isSearching = false
        let home: ListID = n.kind == .journal ? .journal : .notes
        if let shown {
            let lists: [ListID] = [n.kind == .handwritten ? .handwritten : home, home, n.project.map { .project($0) }, n.area.map { .area($0) }, n.area.map { .folder($0) }].compactMap(\.self)
            if !lists.contains(shown) { go(to: home) }
        } else { go(to: home) }
        // It may be the filter that hides it.
        if let tag = activeNoteTag, !n.has(tag: tag) { noteTag = nil }
        openNote(id, finding: words)
    }

    func togglePin(_ id: UUID) {
        guard let n = library.snapshot.note(id) else { return }
        Self.animated { library.setPinned([id], !n.pinned, undo: undo) }
    }

    /// Deletes a note. With the list beside it, the next one takes its place.
    func deleteNote(_ id: UUID) {
        var next: UUID?
        if noteID == id {
            if showsNotesBeside, let shown {
                let all = noteSections(in: shown).flatMap(\.notes).map(\.id)
                if let i = all.firstIndex(of: id) { next = i + 1 < all.count ? all[i + 1] : i > 0 ? all[i - 1] : nil }
            }
            // Left before it goes, or its page would say for a moment that another device deleted it, and could stay there.
            if let next { openNote(next) } else { leaveNote() }
        }
        // A blank one is gone already.
        guard library.snapshot.note(id) != nil else { return }
        Self.animated { library.deleteNotes([id], undo: undo) }
    }

    func move(_ notes: [UUID], to place: NotePlace) {
        Self.animated { library.moveNotes(notes, to: place, undo: undo) }
    }
}

extension Note {
    /// The project, area or folder it's in.
    func home(in s: LibrarySnapshot) -> (title: String, symbol: String, list: ListID)? {
        if let p = s.project(project) { return (p.title.isEmpty ? "New Project" : p.title, "circle", .project(p.id)) }
        if let a = s.area(area) { return (a.title.isEmpty ? "New Area" : a.title, areaSymbol(a.title), .area(a.id)) }
        if let f = s.folder(area) { return (f.title.isEmpty ? "New Folder" : f.title, "folder", .folder(f.id)) }
        return nil
    }
}
