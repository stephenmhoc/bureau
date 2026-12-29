import BureauCore
import BureauKit
import SwiftUI

/// All Notes, one folder, Handwritten or Agent Notes: notes grouped by when they were edited, with search and a new note along the bottom.
/// A real `List`, for its swipes and arrow keys.
struct NoteListScreen: View {
    let model: ScreenModel
    let list: ListID
    /// Whether this is a screen of its own, on an iPhone or in a small window.
    let fillsWindow: Bool
    var hidesSidebar = false
    /// Whether the open note is beside the list, which marks its row.
    var isBeside = false
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var search = NoteSearch()
    @State private var showsTitle = false
    @State private var isLeavingNote = false
    @State private var bottomGap: CGFloat = 0
    @FocusState private var searching: Bool
    @Namespace private var glass

    private var isNight: Bool { list == .journal }

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let sections = q.isEmpty ? model.noteSections(in: list) : search.found.isEmpty ? [] : [NoteSection(id: "found", title: "", notes: search.found.map(\.note))]
        let tags = isNight || !q.isEmpty ? [] : library.noteTags(in: list)
        List(selection: Binding(get: { isBeside ? model.noteID : nil }, set: { if isBeside, let id = $0 { open(id) } })) {
            ListHeader(model: model, list: list).padding(.top, fillsWindow ? 0 : 8).modifier(PlainRow()).selectionDisabled()
            if !tags.isEmpty { NoteTagFilter(tags: tags, selection: Binding(get: { model.activeNoteTag }, set: { model.noteTag = $0 })).modifier(PlainRow()).selectionDisabled() }
            if isNight, q.isEmpty { NightlyNoteRow { isLeavingNote = true }.padding(.top, 10).modifier(PlainRow()).selectionDisabled() }
            ForEach(sections) { section in
                if !section.title.isEmpty {
                    Text(section.title).font(.body.bold()).foregroundStyle(Palette.ink)
                        .padding(.horizontal, 10).padding(.top, 14).padding(.bottom, 4)
                        .modifier(PlainRow()).selectionDisabled()
                        .accessibilityAddTraits(.isHeader)
                }
                ForEach(section.notes) { row($0) }
            }
            if sections.isEmpty, q.isEmpty || search.query == q { empty(q).modifier(PlainRow()).selectionDisabled() }
        }
        #if DEBUG
        .onAppear { if query.isEmpty { query = SampleLaunchOptions.query } }
        #endif
        .onChange(of: list) { query = "" }
        .task(id: q.isEmpty ? [] : [q, library.version, "\(list)"]) { await search.update(q, in: list, library: library) }
        .listStyle(.plain)
        .environment(\.defaultMinListRowHeight, 1)
        .scrollContentBackground(.hidden)
        .contentMargins(.bottom, 110, for: .scrollContent)
        .animation(Motion.rows(reduce: reduceMotion), value: sections.map(\.rows))
        .scrollDismissesKeyboard(.immediately)
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 40 } action: { _, new in
            withAnimation(.smooth(duration: 0.16)) { showsTitle = new }
        }
        .gesture(TwoFingerTap { model.undoLast() })
        .safeAreaBar(edge: .top, spacing: 0) { bar }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom > 60 ? 10 : max(0, 34 - $0.safeAreaInsets.bottom) } action: { bottomGap = $0 }
        .overlay {
            // It comes up with its own keyboard only, not the one of a note beside it or on its way out.
            bottomBar.frame(maxWidth: .infinity)
                .background(alignment: .bottom) {
                    // Rows fade out under the glass, or their words would run through the search field's.
                    let pane = isNight ? Palette.night : Palette.pane
                    LinearGradient(stops: [.init(color: pane.opacity(0), location: 0), .init(color: pane.opacity(0.9), location: 0.45), .init(color: pane, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .padding(.top, -24).ignoresSafeArea().allowsHitTesting(false)
                }
                .frame(maxHeight: .infinity, alignment: .bottom).ignoresSafeArea(searching ? [] : .keyboard)
        }
        .background((isNight ? Palette.night : Palette.pane).ignoresSafeArea())
        .environment(\.colorScheme, isNight ? .dark : scheme).environment(\.isNight, isNight)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background { SwipeBackEnabler(isNight: isNight) }
        .sheet(isPresented: $isLeavingNote) { NightlyNoteForm(library: library) { isLeavingNote = false } }
    }

    /// At what was searched for, when it was found by searching.
    private func open(_ id: UUID) {
        let words = SearchWords(query)
        model.openNote(id, finding: words.isEmpty ? nil : words)
    }

    private func row(_ note: Note) -> some View {
        let selected = isBeside && model.noteID == note.id
        return NoteRow(note: note, list: list, found: query.isEmpty ? nil : search.found.first { $0.id == note.id })
            .padding(10)
            .modifier(PlainRow(isSelected: selected))
            .contentShape(Rectangle())
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
            .onTapGesture { searching = false; open(note.id) }
            .accessibilityAction { open(note.id) }
            .accessibilityAddTraits(selected ? .isSelected : [])
            .tag(note.id)
            .swipeActions(edge: .leading) {
                if note.kind != .journal {
                    Button(note.pinned ? "Unpin" : "Pin", systemImage: note.pinned ? "pin.slash.fill" : "pin.fill") { model.togglePin(note.id) }.tint(Palette.star)
                }
            }
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash.fill", role: .destructive) { model.deleteNote(note.id) }.tint(Palette.due)
                if note.kind != .journal {
                    Button("Move", systemImage: "folder.fill") { model.noteRequest = NoteRequest(kind: .move, notes: [note.id]) }.tint(Palette.blue)
                }
            }
            .contextMenu { NoteMenu(note: note, model: model) }
    }

    @ViewBuilder private func empty(_ q: String) -> some View {
        if q.isEmpty, isNight {
            // Under the row for a note to Nightly, which is what there is to do here before the first entry.
            Text("What Nightly writes at night will appear here.").font(.subheadline).foregroundStyle(Palette.muted)
                .multilineTextAlignment(.center).frame(maxWidth: .infinity).padding(.horizontal, 24).padding(.top, 48)
        } else if q.isEmpty { EmptyList(list: list) } else {
            Text("No notes match “\(q)”").foregroundStyle(Palette.muted).frame(maxWidth: .infinity).padding(.top, 60)
        }
    }

    // MARK: Bars

    private func barIcon(_ symbol: String) -> some View {
        Image(systemName: symbol).font(.system(size: 18, weight: .medium)).foregroundStyle(Palette.ink)
    }

    private func sortMenu(@ViewBuilder label: () -> some View) -> some View {
        Menu {
            NoteOrderItems(library: library, list: list)
            if case .folder(let id) = list {
                Divider()
                Button("Delete Folder", systemImage: "trash", role: .destructive) { model.askToDeleteList(RecordRef(.area, id)) }
            }
        } label: { label() }
            .buttonStyle(.plain)
            .accessibilityLabel(list.isFolder ? "More" : "Sort Notes")
    }

    private var bar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if fillsWindow {
                    BackButton(title: "Lists") { model.shown = nil }
                } else if hidesSidebar {
                    GlassButton(title: "Lists", symbol: "sidebar.left") { withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = true } }
                }
                Spacer(minLength: 0)
                if !isNight {
                    if list == .notes {
                        HStack(spacing: 0) {
                            Button { model.newFolder() } label: { barIcon("folder.badge.plus").frame(width: 48, height: 46).contentShape(Rectangle()) }
                                .accessibilityLabel("New Folder")
                            sortMenu { barIcon("ellipsis").frame(width: 44, height: 46).contentShape(Rectangle()) }
                        }
                        .buttonStyle(.plain)
                        .padding(.horizontal, 3)
                        .modifier(MockupGlass(shape: .capsule))
                    } else {
                        sortMenu { GlassCircle(symbol: "ellipsis") }
                    }
                }
            }
            .frame(minHeight: 46)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .containerCornerOffset(.leading, sizeToFit: true)
        .overlay {
            Text(list.title(in: library.snapshot)).font(.headline).foregroundStyle(Palette.ink)
                .opacity(showsTitle ? 1 : 0).offset(y: showsTitle ? 0 : 8).blur(radius: showsTitle ? 0 : 4)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        .padding(.horizontal, fillsWindow ? 16 : 18)
        .offset(y: fillsWindow ? -4 : 3)
        .frame(height: fillsWindow ? 62 : 56, alignment: .top)
    }

    /// Search within reach of a thumb, and a new note where a new to-do is made elsewhere.
    private var bottomBar: some View {
        let size: CGFloat = isBeside ? 50 : AddButton.size
        return GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                HStack(spacing: 8) {
                    Glyph("magnifyingglass", size: 20).foregroundStyle(Palette.metaIcon)
                    TextField("Search", text: $query).focused($searching).submitLabel(.search).autocorrectionDisabled()
                        .foregroundStyle(Palette.ink)
                    if !query.isEmpty {
                        Button("Clear Text", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Palette.metaIcon).frame(width: 30, height: 44)
                    }
                }
                .padding(.horizontal, 18).frame(height: size)
                .contentShape(.capsule)
                .onTapGesture { searching = true }
                .modifier(MockupGlass(shape: .capsule))
                if searching || !query.isEmpty {
                    GlassButton(title: "Cancel Search", symbol: "xmark", size: size) { query = ""; searching = false }
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                } else if !isNight {
                    ComposeButton(size: size) { model.newNote() }
                        .transition(.scale(scale: 0.5).combined(with: .opacity))
                }
            }
        }
        .animation(Motion.release(reduce: reduceMotion), value: searching || !query.isEmpty)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.leading, isBeside ? 14 : 22).padding(.trailing, isBeside ? 14 : 26)
        .frame(maxWidth: 700)
        .padding(.bottom, bottomGap)
    }
}

/// All, then the tags on a list's notes, to show only those with one.
private struct NoteTagFilter: View {
    let tags: [String]
    @Binding var selection: String?

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                chip("All", on: selection == nil) { selection = nil }
                ForEach(tags, id: \.self) { tag in chip(tag, on: selection == tag) { selection = selection == tag ? nil : tag } }
            }
            .padding(.horizontal, 10)
        }
        .scrollIndicators(.never)
        .padding(.top, 10).padding(.bottom, 2)
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button { ScreenModel.animated(action) } label: {
            Text(title).type(15).fontWeight(.medium).foregroundStyle(on ? .white : Palette.muted)
                .padding(.horizontal, 14).padding(.vertical, 6)
                .background(Capsule().fill(on ? Palette.metaIcon : Palette.pill))
                .contentShape(Capsule().inset(by: -4))
        }
        .buttonStyle(ChipStyle())
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

private struct ComposeButton: View {
    let size: CGFloat
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "square.and.pencil").font(.system(size: size * 0.4, weight: .medium)).foregroundStyle(.white).offset(x: 1, y: -1)
                .frame(width: size, height: size).contentShape(Circle())
                .modifier(MockupGlass(shape: .circle, tint: Palette.blue))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("New Note")
    }
}

/// A row with nothing of the list's own look, as wide as other lists' rows.
private struct PlainRow: ViewModifier {
    var isSelected = false
    @Environment(\.isNight) private var isNight

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
            .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
            .listRowSeparator(.hidden)
            .listRowBackground(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(!isSelected ? .clear : isNight ? Color(hex: 0x322C57) : Palette.rowSelection).padding(.horizontal, 12))
    }
}

/// Back, on glass, saying where to.
struct BackButton: View {
    let title: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) { Glyph("chevron.left", size: 20); Text(title).lineLimit(1) }
                .font(.body).foregroundStyle(Palette.ink)
                .padding(.leading, 10).padding(.trailing, 16).frame(height: 46).contentShape(.capsule)
                .modifier(MockupGlass(shape: .capsule))
        }
        .buttonStyle(.plain)
    }
}

/// The iPad's notes: the list with the open note beside it, or one over the other when there isn't room for both.
struct NotesPane: View {
    let model: ScreenModel
    let list: ListID
    let hidesSidebar: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let beside = geo.size.width >= 700
            Group {
                if beside {
                    HStack(spacing: 0) {
                        NoteListScreen(model: model, list: list, fillsWindow: false, hidesSidebar: hidesSidebar, isBeside: true).frame(width: 330)
                        Rectangle().fill(list == .journal ? Color.white.opacity(0.1) : Palette.separator).frame(width: 0.5).ignoresSafeArea()
                        ZStack {
                            (list == .journal ? Palette.night : Palette.pane).ignoresSafeArea()
                            if let note = model.note {
                                NoteScreen(model: model, editor: note, back: model.trail.isEmpty ? nil : model.noteBackTitle).id(note.id).transition(.opacity.animation(.easeOut(duration: 0.12)))
                            } else if model.library.snapshot.hasNotes(in: list) {
                                // An empty list says so itself, once.
                                Glyph(list.symbol, size: 72).foregroundStyle(Palette.metaIcon.opacity(0.35)).accessibilityHidden(true)
                            }
                        }
                    }
                } else {
                    ZStack {
                        NoteListScreen(model: model, list: list, fillsWindow: false, hidesSidebar: hidesSidebar)
                            .accessibilityHidden(model.note != nil)
                        NoteOver(model: model)
                    }
                }
            }
            .onChange(of: beside, initial: true) { _, on in
                model.showsNotesBeside = on
                // Something to read, rather than an empty half.
                if on, model.note == nil, let first = model.noteSections(in: list).first?.notes.first { model.openNote(first.id) }
            }
            // Going from one notes list to another, the next has appeared already.
            .onDisappear { if model.shown?.isNotes != true { model.showsNotesBeside = false } }
        }
    }
}

/// The open note, sliding in over the list it was opened from.
struct NoteOver: View {
    let model: ScreenModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let note = model.note {
                NoteScreen(model: model, editor: note, back: model.noteBackTitle).id(note.id)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                    .zIndex(1)
            }
        }
        .animation(Motion.rows(reduce: reduceMotion), value: model.noteID)
    }
}
