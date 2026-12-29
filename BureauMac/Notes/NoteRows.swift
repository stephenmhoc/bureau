import BureauCore
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    /// Notes dragged within Bureau: onto an area, a project, a folder or the Trash. Declared in project.yml.
    nonisolated static let bureauNotes = UTType(exportedAs: "com.merimerimeri.bureau.note-ids")
}

/// What a dragged note carries: its id, and its words as text for other apps.
nonisolated struct NoteDrag: Codable, Transferable, Hashable {
    var ids: [UUID]
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .bureauNotes)
        ProxyRepresentation(exporting: \.text)
    }
}

/// What a list in the sidebar takes: to-dos or notes. One type, since a view takes drops of only one.
nonisolated enum ListDrop: Transferable {
    case todos([UUID])
    case notes([UUID])

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .bureauTodos) { .todos(try JSONDecoder().decode(TodoDrag.self, from: $0).ids) }
        DataRepresentation(importedContentType: .bureauNotes) { .notes(try JSONDecoder().decode(NoteDrag.self, from: $0).ids) }
    }
}

/// What acts on notes: a main window, or a note's own.
@MainActor
protocol NoteHost: AnyObject {
    var library: Library { get }
    var undo: UndoManager? { get }
    var noteEditor: NoteEditor? { get }
    /// The note on screen, which while searching is the one chosen in the results.
    var shownEditor: NoteEditor? { get }
    /// The notes a command acts on: those selected, or the open one.
    var noteTargets: [UUID] { get }
    /// Whether History is open beside the note.
    var showsNoteHistory: Bool { get set }
    func deleteNotes(_ ids: [UUID])
    func moveNotes()
    func tagNotes()
}

extension NoteHost {
    var shownEditor: NoteEditor? { noteEditor }
    var pinnable: [Note] { noteTargets.compactMap { library.snapshot.note($0) }.filter { $0.kind != .journal } }

    func togglePinned() {
        let notes = pinnable
        guard !notes.isEmpty else { return }
        library.setPinned(notes.map(\.id), !notes.allSatisfy(\.pinned), undo: undo)
    }
}

/// The right-click menu on notes.
struct NoteContextMenu: View {
    let ids: [UUID]
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let notes = ids.compactMap { library.snapshot.note($0) }, mine = notes.filter { $0.kind != .journal }
        if !notes.isEmpty {
            Button("Open in New Window") { for n in notes { openWindow(id: NoteWindow.sceneID, value: n.id) } }
            if notes.count == 1, let note = notes.first {
                Button("Copy Link") { NoteLinks.copy(note.id, in: library.snapshot) }
                NoteShareMenu(hasPage: note.page != nil) { NoteSharing.share($0, note, app: model.app, window: model.window) }
            }
            if !mine.isEmpty {
                Divider()
                Button(mine.allSatisfy(\.pinned) ? "Unpin" : "Pin") { library.setPinned(mine.map(\.id), !mine.allSatisfy(\.pinned), undo: model.undo) }
                Button("Tags…") { model.tagNotes(mine.map(\.id)) }
                BlogMarkButton(notes: mine, library: library, undo: model.undo)
                Menu("Move to") {
                    ForEach(NotePlacePicker.destinations(in: library)) { d in
                        Button { library.moveNotes(mine.map(\.id), to: d.place, undo: model.undo) } label: { Label { Text(d.title); if let inside = d.inside { Text(inside) } } icon: { Image(systemName: d.symbol) } }
                    }
                }
            }
            Divider()
            Button(notes.count == 1 ? "Delete Note" : "Delete \(notes.count) Notes", role: .destructive) { model.deleteNotes(notes.map(\.id)) }
        }
    }
}

/// A folder as a row: in its area's or project's list, among an area's notes, or in the folder it's in.
struct FolderRow: View {
    let folder: Folder
    let model: WindowModel
    /// Beside a note, where rows are smaller.
    var isInColumn = false
    @Environment(Library.self) private var library
    @State private var hovering = false

    var body: some View {
        let n = library.snapshot.noteCount(in: .folder(folder.id))
        Button { model.go(to: .folder(folder.id)) } label: {
            HStack(spacing: 10) {
                Image(systemName: "folder").font(.system(size: 13)).foregroundStyle(Palette.note).frame(width: 18)
                Text(folder.name).font(.system(size: isInColumn ? 13 : 14, weight: .medium)).foregroundStyle(Palette.ink)
                Spacer(minLength: 8)
                if n > 0 { Text("\(n)").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.muted) }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.metaIcon)
            }
            .lineLimit(1)
            .padding(.horizontal, isInColumn ? 12 : 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Palette.pill.opacity(0.6) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .modifier(SidebarDrop(model: model, target: .folder(folder.id)))
        .contextMenu { model.menu(for: folder, undo: model.undo) }
        .accessibilityLabel("Folder, \(folder.name), \(n) note\(n == 1 ? "" : "s")")
    }
}

/// An area's or project's notes, as compact rows at the end of its list.
struct ListNoteRow: View {
    let note: Note
    let model: WindowModel
    @Environment(Library.self) private var library
    @State private var hovering = false

    var body: some View {
        Button { model.openNoteOverList(note.id) } label: {
            HStack(spacing: 10) {
                Image(systemName: note.kind == .handwritten ? "pencil" : "note.text").font(.system(size: 13)).foregroundStyle(Palette.note).frame(width: 18)
                Text(note.displayTitle).font(.system(size: 14)).foregroundStyle(Palette.ink).layoutPriority(1)
                Text(note.preview).font(.system(size: 12)).foregroundStyle(Palette.muted)
                Spacer(minLength: 8)
                ForEach(note.tags.prefix(3), id: \.self) { TagChip(tag: $0) }.font(.system(size: 11)).foregroundStyle(Palette.muted)
                if note.pinned { Image(systemName: "pin.fill").font(.system(size: 9)).foregroundStyle(Palette.metaIcon) }
                if let agent = note.agentName { AgentBadge(name: agent).font(.system(size: 11)) }
                Text(NoteDates.row(note.editedAt, today: library.today, calendar: library.calendar))
                    .font(.system(size: 11.5)).foregroundStyle(Palette.muted).fixedSize()
            }
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(height: 30)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Palette.pill.opacity(0.6) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .noteDrag([note.id], model)
        .contextMenu { NoteContextMenu(ids: [note.id], model: model) }
        .accessibilityLabel("Note, \(note.displayTitle)")
    }
}

/// A pinned note on Today: its title and first words, on a quiet card.
struct PinnedNoteCard: View {
    let note: Note
    let model: WindowModel
    @Environment(Library.self) private var library

    var body: some View {
        Button { model.openNoteOverList(note.id) } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(note.displayTitle).font(.system(size: 14.5, weight: .semibold, design: .serif)).foregroundStyle(Palette.ink)
                if !note.preview.isEmpty { Text(note.preview).font(.system(size: 13, design: .serif)).foregroundStyle(Palette.muted) }
                if let place = library.snapshot.place(of: note) {
                    Label(place.name, systemImage: place.symbol).labelStyle(.tightIcon).font(.system(size: 11)).foregroundStyle(Palette.muted).padding(.top, 2)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.card)
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.separator, lineWidth: 1))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .noteDrag([note.id], model)
        .contextMenu { NoteContextMenu(ids: [note.id], model: model) }
        .accessibilityLabel("Pinned note, \(note.displayTitle)")
    }
}

extension View {
    func noteDrag(_ ids: [UUID], _ model: WindowModel) -> some View {
        let titles = ids.compactMap { model.library.snapshot.note($0)?.displayTitle }
        return draggable(NoteDrag(ids: ids, text: titles.joined(separator: "\n"))) {
            Label(ids.count == 1 ? titles.first ?? "Note" : "\(ids.count) Notes", systemImage: "note.text")
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        }
    }
}
