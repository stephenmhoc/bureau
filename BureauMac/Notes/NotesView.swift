import BureauCore
import BureauKit
import SwiftUI

/// An area's notes or blog, a folder, All Notes, Handwritten or Agent Notes: its folders and notes in a column, by when they were last edited, and the chosen
/// one open beside it.
struct NotesView: View {
    let model: WindowModel
    @AppStorage("notes.columnWidth") private var width = 280.0
    /// The width while the divider is being dragged.
    @State private var dragged: Double?

    private static let narrowest = 200.0, widest = 460.0, page = 320.0
    static let minWidth = narrowest + page

    var body: some View {
        GeometryReader { geo in
            // The page keeps room to write in, whatever width was saved in a wider window.
            let shown = min(max(dragged ?? width, Self.narrowest), Self.widest, max(Self.narrowest, geo.size.width - Self.page))
            HStack(spacing: 0) {
                NotesColumn(model: model).frame(width: shown)
                Rectangle().fill(model.list == .journal ? Color.white.opacity(0.09) : Palette.separator).frame(width: 1)
                    .overlay {
                        Color.clear.frame(width: 9).contentShape(Rectangle())
                            .pointerStyle(.columnResize)
                            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("notes"))
                                .onChanged { dragged = $0.location.x }
                                .onEnded { _ in
                                    if let dragged { width = min(max(dragged, Self.narrowest), Self.widest) }
                                    dragged = nil
                                })
                            .accessibilityHidden(true)
                    }
                    .zIndex(1)
                Group {
                    if let editor = model.noteEditor { NotePane(editor: editor, showsHistory: Bindable(model).showsNoteHistory) } else { placeholder }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .popover(isPresented: Bindable(model).isMovingNotes, attachmentAnchor: .point(.top), arrowEdge: .bottom) {
                    NotePlacePicker(ids: model.noteTargets, library: model.library, undo: model.undo) { model.isMovingNotes = false }
                }
            }
            .coordinateSpace(.named("notes"))
        }
        .background { if model.list == .journal { NightStyle.background.ignoresSafeArea() } }
    }

    private var placeholder: some View {
        let n = model.noteSelection.count
        return Text(n > 1 ? "\(n) notes selected" : "")
            .font(.system(size: 15))
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NotesColumn: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.appearsActive) private var appearsActive
    @FocusState private var focused: Bool
    @FocusState private var titleFocused: Bool
    @State private var isLeavingNote = false

    var body: some View {
        let sections = model.noteSections, tags = model.list == .journal ? [] : library.noteTags(in: model.list)
        // A tag's notes are from all of them.
        let folders = model.activeNoteTag == nil ? library.snapshot.folders(in: model.list) : []
        let chosen = sections.flatMap(\.notes).map(\.id).filter(model.noteSelection.contains)
        ScrollViewReader { proxy in
            List(selection: $model.noteSelection) {
                header
                    .background(TableHighlightOff())
                    .padding(.top, 12).padding(.bottom, 2)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                    .plainRow()

                if model.list == .journal {
                    NightlyNoteRow { isLeavingNote = true }
                        .popover(isPresented: $isLeavingNote, arrowEdge: .trailing) { NightlyNoteForm(library: library) { isLeavingNote = false } }
                        .padding(.top, 10)
                        .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                        .plainRow()
                }
                if !tags.isEmpty {
                    ScrollView(.horizontal) { TagFilterBar(tags: tags, selection: Binding(get: { model.activeNoteTag }, set: { model.tagFilter = $0 })).padding(.horizontal, 20) }
                        .scrollIndicators(.never)
                        .padding(.top, 8)
                        .listRowInsets(EdgeInsets())
                        .plainRow()
                }
                ForEach(folders) { folder in
                    FolderRow(folder: folder, model: model, isInColumn: true)
                        .padding(.top, folder.id == folders.first?.id ? 8 : 0)
                        .listRowInsets(EdgeInsets(top: 0, leading: 8, bottom: 0, trailing: 8))
                        .plainRow()
                }
                if sections.isEmpty, folders.isEmpty {
                    EmptyListView(list: model.list).frame(maxWidth: .infinity).padding(.top, 90).plainRow()
                }
                ForEach(sections) { section in
                    Text(section.title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(height: section.title.isEmpty ? 0 : nil)
                        .padding(.top, 14).padding(.bottom, 3)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                        .plainRow()
                    rows(section.notes, chosen)
                }
                Color.clear.frame(height: 20).plainRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .environment(\.defaultMinListRowHeight, 1)
            .focused($focused)
            .contextMenu(forSelectionType: UUID.self) { ids in
                NoteContextMenu(ids: model.orderedNotes.map(\.id).filter(ids.contains), model: model)
            } primaryAction: { ids in
                for id in ids { openWindow(id: NoteWindow.sceneID, value: id) }
            }
            .onDeleteCommand { model.deleteNotes(model.noteTargets) }
            .onCopyCommand { model.copyNotes(); return [] }
            .animation(Motion.rows(reduce: reduceMotion), value: sections.map(\.rows))
            .animation(Motion.rows(reduce: reduceMotion), value: folders.map(\.id))
            .onChange(of: model.noteSelection) { _, new in
                if new.count == 1, let id = new.first { proxy.scrollTo(id) }
            }
            .onChange(of: model.noteListFocusRequest) { focused = true }
            .onChange(of: model.list) { isLeavingNote = false }
            .onChange(of: library.snapshot) { model.headerText?.follow() }
            .onChange(of: model.renaming) { focusIfRenaming() }
            .task { focusIfRenaming() }
            .onAppear {
                if !model.wantsNoteFocus, model.renaming == nil { focused = true }
                if let id = model.noteSelection.first { proxy.scrollTo(id) }
            }
        }
    }
}

private extension NotesColumn {
    /// - Parameter chosen: those selected, which are dragged together.
    func rows(_ notes: [Note], _ chosen: [UUID]) -> some View {
        ForEach(notes) { note in
            NoteRow(note: note, list: model.list, selected: model.noteSelection.contains(note.id), strong: focused && appearsActive)
                .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .noteDrag(model.noteSelection.contains(note.id) ? chosen : [note.id], model)
                .swipeActions(edge: .leading) {
                    if note.kind != .journal {
                        Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash" : "pin") { library.setPinned([note.id], !note.pinned, undo: model.undo) }
                            .tint(Palette.note)
                    }
                }
                .swipeActions(edge: .trailing) {
                    Button("Delete", systemImage: "trash", role: .destructive) { model.deleteNotes([note.id]) }
                }
        }
    }

    var header: some View {
        HStack(spacing: 8) {
            Image(systemName: model.list.titleSymbol).font(.system(size: 16, weight: .medium)).foregroundStyle(model.list == .journal ? Palette.evening : model.list.tint)
            if let text = model.headerText {
                TextField("New Folder", text: Bindable(text).shown.title).textFieldStyle(.plain).font(.system(size: 20, weight: .bold)).foregroundStyle(Palette.ink)
                    .focused($titleFocused)
                    .onSubmit { text.finish([.title]); focused = true }
                    .onChange(of: titleFocused) { _, on in if !on { text.finish([.title]) } }
                    .accessibilityLabel("Folder Name")
            } else {
                Text(model.list.title(in: library.snapshot)).font(.system(size: 20, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
            }
            Spacer(minLength: 0)
            if takesFolders {
                Button { model.newFolder() } label: {
                    Label("New Folder", systemImage: "folder.badge.plus").labelStyle(.iconOnly).font(.system(size: 13, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(Palette.muted).help("New Folder")
            }
            if model.list != .journal {
                Menu {
                    NoteOrderItems(library: library, list: model.list)
                    if case .areaBlog(let id) = model.list, let area = library.snapshot.area(id) { AreaBlogMenu(area: area, undo: model.undo) }
                    if case .folder(let id) = model.list, let folder = library.snapshot.folder(id) { Divider(); model.menu(for: folder, undo: model.undo) }
                } label: {
                    Label("Sort Notes", systemImage: "ellipsis").labelStyle(.iconOnly).font(.system(size: 13, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .foregroundStyle(Palette.muted)
                .help("Sort Notes")
            }
        }
    }

    var takesFolders: Bool { switch model.list { case .areaNotes, .folder: true; default: false } }

    func focusIfRenaming() {
        guard let r = model.renaming, r == model.headerText?.ref else { return }
        model.renaming = nil
        titleFocused = true
    }
}

/// A note in the column: its title, when it was edited and its first words, and where it is.
private struct NoteRow: View {
    let note: Note
    let list: ListID
    let selected: Bool
    /// Selected in the list that has the keyboard.
    let strong: Bool
    @Environment(Library.self) private var library

    var body: some View {
        let lit = selected && strong, quiet = lit ? Color.white.opacity(0.85) : Palette.muted
        HStack(spacing: 10) {
            words(lit: lit, quiet: quiet)
            if let page = note.page { PageThumbnail(id: page) } else if let id = NoteImages.first(in: note.body) { NoteThumbnail(id: id).id(id) }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? (strong ? Palette.blue : Palette.pill) : .clear))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private func words(lit: Bool, quiet: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if note.kind == .journal, note.readAt == nil { Circle().fill(lit ? .white : Palette.blue).frame(width: 7, height: 7).accessibilityLabel("Unread") }
                Text(note.displayTitle).font(.system(size: 13, weight: .semibold)).foregroundStyle(lit ? .white : Palette.ink)
                Spacer(minLength: 0)
            }
            HStack(spacing: 6) {
                Text(NoteDates.row(note, in: list, by: library.notesHere.order(of: list), today: library.today, calendar: library.calendar))
                    .foregroundStyle(lit ? .white : Palette.ink).fixedSize()
                Text(note.isUnread ? note.scan?.readBy ?? "" : note.preview.isEmpty ? "No more text" : note.preview)
            }
            .font(.system(size: 12))
            .foregroundStyle(quiet)
            let place = library.snapshot.place(of: note).flatMap { list.isPlain($0.list) ? nil : $0 }
            if place != nil || note.agentName != nil || !note.tags.isEmpty || (note.kind == .handwritten && list != .handwritten) {
                HStack(spacing: 8) {
                    if let place { Label(place.name, systemImage: place.symbol).labelStyle(.tightIcon(lit ? .white : Palette.metaIcon)) }
                    if note.kind == .handwritten, list != .handwritten { Label("Handwritten", systemImage: "pencil").labelStyle(.tightIcon(lit ? .white : Palette.metaIcon)) }
                    if let agent = note.agentName { if lit { Text(AgentStyle.name(agent)).fontWeight(.semibold) } else { AgentBadge(name: agent) } }
                    ForEach(note.tags, id: \.self) { TagChip(tag: $0) }
                }
                .font(.system(size: 11))
                .foregroundStyle(quiet)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A note's first image, small, in its row.
private struct NoteThumbnail: View {
    let id: UUID
    @Environment(AppModel.self) private var app
    @State private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        shape.fill(Palette.pill)
            .frame(width: 38, height: 38)
            .overlay { if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() } }
            .clipShape(shape)
            .overlay(shape.strokeBorder(Palette.rim, lineWidth: 0.5))
        // Again once it has synced, if it wasn't here yet.
        .task(id: [AnyHashable(id), image == nil ? app.syncStatus.lastSynced : nil]) {
            if let new = try? await app.attachments?.thumbnail(for: id, maxPixels: 160) { image = new }
        }
    }
}

/// The toolbar's writing tools: styles, a checklist and a table.
struct NoteFormatButtons: View {
    let editor: NoteEditor

    var body: some View {
        Menu {
            NoteStyleItems(editor: editor, shortcuts: false)
        } label: {
            Label("Style", systemImage: "textformat")
        }
        .menuIndicator(.hidden)
        .help("Style")
        Button("Checklist", systemImage: "checklist") { editor.perform(.block(.check)) }.help("Checklist (⇧⌘L)")
        Button("Table", systemImage: "tablecells") { editor.perform(.table) }.help("Insert Table")
    }
}

/// The toolbar's clock.
struct NoteHistoryButton: View {
    let host: any NoteHost

    var body: some View {
        Toggle("History", systemImage: "clock", isOn: Binding(get: { host.showsNoteHistory }, set: { host.showsNoteHistory = $0 }))
            .help(host.showsNoteHistory ? "Hide History" : "Show History")
    }
}
