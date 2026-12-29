import BureauKit
import SwiftUI

/// A note in a list: its title, when it was edited and its first words, and where it's kept.
struct NoteRow: View {
    let note: Note
    /// The list it's in, whose order says which date it shows.
    var list: ListID?
    /// What a search found it by.
    var found: FoundNote?
    /// Not inside the area or project itself.
    var showsHome = true
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        let s = library.snapshot, unread = note.kind == .journal && note.readAt == nil, big = textSize.isAccessibilitySize
        HStack(alignment: .top, spacing: 12) {
            if let page = note.page, !big { PageThumb(page: page, isFound: found?.isOnPage ?? false) }
            words(s, unread: unread, big: big)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// When it was edited, or written, as its list goes by.
    private var date: String {
        // Found by a search, a page has the date its own list gives it.
        let list = list ?? (note.page != nil ? .handwritten : nil), order = list.map { library.notesHere.order(of: $0) } ?? NoteOrder(), date = note.kind == .journal ? note.createdAt : list.map { note.date(in: $0, by: order, calendar: library.calendar) } ?? note.editedAt
        return note.page != nil && order.by != .edited && order.by != .title ? DayText.written(date, today: library.today, calendar: library.calendar) : DayText.edited(date, today: library.today, calendar: library.calendar)
    }

    private func words(_ s: LibrarySnapshot, unread: Bool, big: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 7) {
                if unread {
                    Circle().fill(Color(light: Palette.journal, dark: Color(hex: 0x8F8BF0))).frame(width: 9, height: 9)
                        .transition(.scale.combined(with: .opacity)).accessibilityLabel("Unread")
                }
                Text(found?.title.attributed ?? AttributedString(note.displayTitle)).fontWeight(.semibold).foregroundStyle(Palette.ink).lineLimit(big ? 3 : 1)
            }
            Text("\(Text(date).foregroundStyle(Palette.ink.opacity(0.8)))  \(Text(found?.excerpt.attributed ?? AttributedString(note.isUnread ? note.scan?.readBy ?? "" : note.preview)))")
                .type(15).foregroundStyle(Palette.muted).lineLimit(big ? 4 : found == nil && note.page == nil ? 1 : 2)
            let home = showsHome ? note.home(in: s).flatMap { list?.isPlain($0.list) == true ? nil : $0 } : nil
            if home != nil || note.agentName != nil || !note.tags.isEmpty {
                FlowLayout(spacing: 12, lineSpacing: 2, minLineHeight: 19) {
                    if let agent = note.agentName { AgentBadge(name: AgentStyle.name(agent)) }
                    if let home {
                        HStack(spacing: 5) { Glyph(home.symbol, size: 14).foregroundStyle(Palette.metaIcon); Text(home.title) }
                    }
                    ForEach(note.tags, id: \.self) { TagChip(tag: $0) }
                }
                .type(14).foregroundStyle(Palette.muted).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The long-press menu on a note, and most of the open note's own.
struct NoteMenu: View {
    let note: Note
    let model: ScreenModel

    var body: some View {
        if note.kind != .journal {
            Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin") { model.togglePin(note.id) }
            Button("Move…", systemImage: "arrow.right") { model.noteRequest = NoteRequest(kind: .move, notes: [note.id]) }
            Button("Tags…", systemImage: "tag") { model.editTags(ofNotes: [note.id]) }
            Button("Link to To-Do…", systemImage: "checkmark.square") { model.noteRequest = NoteRequest(kind: .link, notes: [note.id]) }
            BlogMarkButton(notes: [note], library: model.library, undo: model.undo)
            Button("Publish…", systemImage: "paperplane") { model.noteRequest = NoteRequest(kind: .publish, notes: [note.id]) }
        }
        Menu("Share", systemImage: "square.and.arrow.up") {
            if note.page != nil { PageShareItems { model.share(note.id, as: $0) } } else {
                Button("Text", systemImage: "text.alignleft") { model.share(note.id, as: .text) }
                Button("PDF", systemImage: "doc.richtext") { model.share(note.id, as: .pdf) }
            }
            Button("Markdown", systemImage: "number") { model.share(note.id, as: .markdown) }
        }
        Button("Copy Link", systemImage: "link") { NoteLinker.copy(note.id, in: model.library.snapshot) }
        Button("Print…", systemImage: "printer") { model.share(note.id, as: .print) }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { model.deleteNote(note.id) }
    }
}

/// A folder as a row: in its area or project, or in the folder it's in.
struct FolderRow: View {
    let folder: Folder
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        let n = library.snapshot.noteCount(in: .folder(folder.id))
        Button { model.openFolder(folder.id) } label: {
            HStack(spacing: 14) {
                Glyph("folder", size: 21).foregroundStyle(Palette.note).frame(width: 23)
                Text(folder.name).fontWeight(.semibold).foregroundStyle(Palette.ink).lineLimit(1)
                Spacer(minLength: 8)
                if n > 0 { Text("\(n)").foregroundStyle(Palette.muted).monospacedDigit().accessibilityLabel("\(n) note\(n == 1 ? "" : "s")") }
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoteRowStyle())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu { model.menu(for: folder) }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("folder")
    }
}

extension ScreenModel {
    func menu(for folder: Folder) -> FolderMenu {
        FolderMenu(folder: folder, library: library, undo: undo) { self.newFolder(in: $0) } rename: { self.renameFolder(folder.id) }
            delete: { self.askToDeleteList(folder.ref) }
    }
}

/// An area's or project's folders and its notes, after its to-dos.
struct ListNotes: View {
    var title = "Notes"
    let notes: [Note]
    var folders: [Folder] = []
    let model: ScreenModel

    var body: some View {
        HStack(spacing: 8) {
            Glyph("note.text", size: 17).foregroundStyle(Palette.note)
            Text(title).font(.body.bold()).foregroundStyle(Palette.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.top, 22).padding(.bottom, 6)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        ForEach(folders) { FolderRow(folder: $0, model: model).transition(.opacity) }
        ForEach(notes) { note in
            Button { model.openNote(note.id) } label: { NoteRow(note: note, showsHome: false).padding(10) }
                .buttonStyle(NoteRowStyle())
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
                .contextMenu { NoteMenu(note: note, model: model) }
                .transition(.opacity)
        }
    }
}

struct NoteRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(configuration.isPressed ? Palette.pill : .clear))
    }
}

/// Pinned notes at the end of Today, two to a line.
struct PinnedNotes: View {
    let notes: [Note]
    let model: ScreenModel
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        LazyVGrid(columns: textSize.isAccessibilitySize ? [GridItem(.flexible())] : [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
            ForEach(notes) { note in
                Button { model.openNote(note.id) } label: {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(note.displayTitle).font(.system(.callout, design: .serif, weight: .semibold)).foregroundStyle(Palette.ink)
                            .lineLimit(2).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                        HStack(spacing: 5) {
                            Image(systemName: "pin.fill").imageScale(.small).foregroundStyle(Palette.note).accessibilityLabel("Pinned")
                            Text(note.home(in: library.snapshot)?.title ?? DayText.edited(note.editedAt, today: library.today, calendar: library.calendar)).lineLimit(1)
                        }
                        .type(13).foregroundStyle(Palette.muted)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, minHeight: 74, maxHeight: .infinity, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.tray))
                    .contentShape(Rectangle())
                }
                .buttonStyle(ChipStyle())
                .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contextMenu { NoteMenu(note: note, model: model) }
                .accessibilityElement(children: .combine)
                .transition(.scale(scale: 0.94).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 6).padding(.top, 26)
    }
}
