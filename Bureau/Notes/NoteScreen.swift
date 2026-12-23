import BureauKit
import SwiftUI

/// An open note: its page under glass buttons, as in the mockups. The journal's is the same page at night, to read only.
struct NoteScreen: View {
    let model: ScreenModel
    let editor: NoteEditor
    /// Where Back goes. nil with the list beside it.
    let back: String?
    /// Whether this is a screen of its own, on an iPhone or in a small window.
    var fillsWindow = false
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var scheme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var barHeight: CGFloat = 62

    private var isNight: Bool { editor.isReadOnly }
    private var pane: Color { isNight ? Palette.night : Palette.pane }

    var body: some View {
        GeometryReader { geo in
            // Beside the page when there's room for both, or else over it.
            let beside = geo.size.width >= 740, history = editor.showsHistory ? editor.history : nil
            HStack(spacing: 0) {
                page
                if beside, let history {
                    NoteHistoryView(editor: editor, history: history) { close() }
                        .frame(width: 340)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .background {
                            let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
                            shape.fill(Palette.tray).stroke(Palette.rim, lineWidth: 0.5).shadow(color: .black.opacity(0.12), radius: 16, y: 6)
                        }
                        .padding(.trailing, 14).padding(.vertical, 8)
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .background(pane.ignoresSafeArea())
            .sheet(isPresented: Binding(get: { history != nil && !beside }, set: { if !$0, !beside { editor.showsHistory = false } })) {
                if let history = editor.history {
                    NoteHistoryView(editor: editor, history: history) { close() }
                        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
                        .environment(library).environment(app)
                }
            }
        }
        .ignoresSafeArea(.keyboard)
    }

    private func close() { withAnimation(Motion.rows(reduce: reduceMotion)) { editor.showsHistory = false } }

    private var page: some View {
        let note = library.snapshot.note(editor.id)
        let image = note.flatMap { n in n.page.map { NoteImage(id: $0, alt: n.scan?.pageName ?? "") } }
        return GeometryReader { geo in
            let safe = geo.safeAreaInsets, showsBar = image != nil && !editor.isEditing, barGap = max(4, 34 - safe.bottom)
            Page(editor: editor, files: app.attachments, covered: UIEdgeInsets(top: safe.top + barHeight, left: 0, bottom: safe.bottom + (image == nil ? 0 : barGap + PageBar.height), right: 0),
                 paper: image, isUnread: note?.isUnread ?? false,
                 footer: PageTodosBox.isWanted(note, in: library.snapshot) ? PageTodosBox(id: editor.id, model: model, isWide: sizeClass == .regular).environment(library).environment(app) : nil,
                 header: NoteHeader(id: editor.id, model: model, isNight: isNight, history: editor.history, review: Self.review(editor, library, app)).environment(library).environment(app))
                .ignoresSafeArea()
                .overlay(alignment: .top) {
                    // Text fades out under the buttons.
                    LinearGradient(stops: [.init(color: pane, location: 0), .init(color: pane.opacity(0.97), location: 0.72), .init(color: pane.opacity(0), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: safe.top + barHeight + 14).ignoresSafeArea().allowsHitTesting(false)
                }
                .overlay(alignment: .top) {
                    VStack(spacing: 0) {
                        bar(note)
                        if editor.session.conflict != nil { ConflictBanner(editor: editor).transition(banner) }
                    }
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { barHeight = $0 }
                    .animation(Motion.card(reduce: reduceMotion), value: editor.session.conflict == nil)
                }
                .overlay(alignment: .top) {
                    if editor.adding > 0 { AddingPill(count: editor.adding).padding(.top, barHeight).transition(.opacity) }
                }
                .animation(.easeOut(duration: 0.2), value: editor.adding > 0)
                .overlay(alignment: .bottom) {
                    // Gives way to the format bar while I write.
                    if showsBar {
                        PageBar(editor: editor) { model.share(editor.id, as: $0, from: $1) }
                            .padding(.horizontal, 16).padding(.bottom, barGap)
                            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    }
                }
                .animation(Motion.card(reduce: reduceMotion), value: showsBar)
        }
        .ignoresSafeArea(.keyboard)
        .overlay {
            // Deleted by another device while I had it open. Typing would bring it back, and so does this.
            if note == nil, model.noteID == editor.id { gone.transition(.opacity) }
        }
        .animation(.easeOut(duration: 0.2), value: note == nil)
        .background(pane.ignoresSafeArea())
        .environment(\.colorScheme, isNight ? .dark : scheme).environment(\.isNight, isNight)
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background { if fillsWindow { SwipeBackEnabler(isNight: isNight) } }
        .onAppear { editor.openLink = Self.opener(model) }
        .sheet(item: Binding(get: { editor.linker?.draft }, set: { editor.linker?.draft = $0 }), onDismiss: { editor.linker?.sheetClosed() }) { draft in
            LinkSheet(draft: draft, done: { editor.linker?.finish() }, remove: { editor.linker?.finish(removing: true) })
        }
        .onChange(of: app.syncStatus.lastSynced) { editor.syncChanged() }
        .onChange(of: note == nil) { _, isGone in if isGone { editor.stopEditing() } }
    }

    private var banner: AnyTransition { reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity) }

    private func bar(_ note: Note?) -> some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if let back { BackButton(title: back) { model.leaveNote() } }
                Spacer(minLength: 0)
                // Where there's room. On an iPhone it's in the menu.
                if let note, !isNight, sizeClass == .regular { PublishPill { model.noteRequest = NoteRequest(kind: .publish, notes: [note.id]) } }
                if let note {
                    Menu {
                        Section {
                            Button("Find in Note", systemImage: "magnifyingglass") { editor.find() }
                            if !isNight { Button("History", systemImage: "clock.arrow.circlepath") { editor.showHistory(library, app.revisionSource) } }
                        }
                        NoteMenu(note: note, model: model)
                    } label: { GlassCircle(symbol: "ellipsis") }
                        .buttonStyle(.plain)
                        .accessibilityLabel("More")
                }
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .containerCornerOffset(.leading, sizeToFit: true)
        .overlay {
            let shows = editor.isScrolled || isNight
            Text(isNight ? "Agent Journal" : note?.displayTitle ?? "").font(.headline).foregroundStyle(Palette.ink).lineLimit(1).accessibilityHidden(true)
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                .padding(.leading, back == nil ? 56 : 112).padding(.trailing, 56)
                .opacity(shows ? 1 : 0).offset(y: shows ? 0 : 8).blur(radius: shows ? 0 : 4)
                .allowsHitTesting(false)
        }
        .padding(.horizontal, fillsWindow ? 16 : 18)
        .offset(y: fillsWindow ? -4 : 3)
        .frame(height: fillsWindow ? 62 : 60, alignment: .top)
    }

    private var gone: some View {
        ContentUnavailableView {
            Label("This note was deleted", systemImage: "trash")
        } description: { Text("It was deleted on another device, and it’s in the Trash.") } actions: {
            Button("Put Back") { library.putBack([editor.id], undo: model.undo) }.buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
        }
        .background(pane)
        .padding(.top, 62)
    }

    /// Kept by the editor's own view, so it doesn't keep the editor.
    private static func review(_ editor: NoteEditor, _ library: Library, _ app: AppModel) -> () -> Void {
        { [weak editor] in editor?.showHistory(library, app.revisionSource) }
    }

    /// Links come from whoever wrote the note, agents included, so only ones that can do no harm are opened.
    // Static, since the editor keeps it, and this view keeps the editor.
    private static func opener(_ model: ScreenModel) -> (String) -> Void {
        { [weak model] link in
            guard let url = NoteEditor.url(link) else { return }
            if case .route(let route)? = AppLink(url) { model?.follow(route, inNote: true) } else { UIApplication.shared.open(url) }
        }
    }
}

/// The editor's page, in whatever view shows it now: turning an iPad or resizing its window moves it, cursor and all.
private struct Page<Header: View, Footer: View>: UIViewRepresentable {
    let editor: NoteEditor
    let files: AttachmentStore?
    let covered: UIEdgeInsets
    /// The page a handwritten note was written on, and whether nobody has read it.
    let paper: NoteImage?
    let isUnread: Bool
    let footer: Footer?
    let header: Header

    func makeUIView(context: Context) -> Holder { Holder(editor.page) }

    func updateUIView(_ view: Holder, context: Context) {
        // Before it's laid out, so images have their room from the start.
        editor.files = files
        editor.page.covered = covered
        editor.setPaper(paper, isUnread: isUnread)
        editor.view.setFooter(footer.map { f in UIHostingConfiguration { f }.margins(.all, 0) })
        editor.view.setHeader(UIHostingConfiguration { header }.margins(.all, 0))
    }

    final class Holder: UIView {
        private let page: NotePage

        init(_ page: NotePage) {
            self.page = page
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        // SwiftUI can make a holder it never shows, so only one on screen takes the page.
        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil, page.superview !== self { addSubview(page) }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            if page.superview === self { page.frame = bounds }
        }
    }
}

/// The line under a note's title: when it was edited, who wrote it and where it's kept. Then its to-dos.
private struct NoteHeader: View {
    let id: UUID
    let model: ScreenModel
    let isNight: Bool
    /// For what's been reviewed here since the server last counted.
    let history: NoteHistoryModel?
    let review: () -> Void
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if let note = library.snapshot.note(id) {
            VStack(alignment: .leading, spacing: 12) {
                FlowLayout(spacing: 12, lineSpacing: 4, minLineHeight: 22) {
                    badges(note)
                    if note.page != nil, let scan = note.scan {
                        HStack(spacing: 5) { Glyph("pencil", size: 14).foregroundStyle(Palette.metaIcon); Text(scan.place).truncationMode(.middle) }.accessibilityElement(children: .combine)
                        Text(DayText.written(note.written(library.calendar), today: library.today, calendar: library.calendar))
                        Text(scan.readBy)
                    } else { Text(date(note)) }
                    if let home = note.home(in: library.snapshot) {
                        Button { model.go(to: home.list) } label: {
                            HStack(spacing: 5) { Glyph(home.symbol, size: 14).foregroundStyle(Palette.metaIcon); Text(home.title) }
                                .contentShape(Rectangle().inset(by: -10))
                        }
                        .buttonStyle(.plain)
                    }
                    if note.kind == .journal { ForEach(note.tags, id: \.self) { TagChip(tag: $0) } }
                    else { ForEach(note.tags, id: \.self) { tag in
                        Button { model.editTags(ofNotes: [note.id]) } label: { TagChip(tag: tag).contentShape(Rectangle().inset(by: -10)) }
                            .buttonStyle(.plain)
                            .accessibilityHint("Opens Tags")
                            .contextMenu { Button("Remove “\(tag)”", systemImage: "xmark") { library.changeTags([note.id], [tag], adding: false, undo: model.undo) } }
                    } }
                    if note.pinned { Image(systemName: "pin.fill").imageScale(.small).foregroundStyle(Palette.note).accessibilityLabel("Pinned") }
                    PublishStatusLine(note: note, publishing: app.publishing, size: 14) { model.noteRequest = NoteRequest(kind: .publish, notes: [note.id]) }
                }
                .type(14).foregroundStyle(Palette.muted).lineLimit(textSize.isAccessibilitySize ? 3 : 1)
                // Those found on the page are under its text.
                let found = Set(library.snapshot.pageTodos(of: note).map(\.id)), todos = library.snapshot.linkedTodos(of: note.ref).filter { !found.contains($0.id) }
                if !todos.isEmpty { linked(todos, note) }
                LinkedFrom(note: id, color: Palette.muted, size: 14) { model.follow(.record($0), inNote: true) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Who wrote it or last changed it, and what's left to look at, which opens History.
    @ViewBuilder private func badges(_ note: Note) -> some View {
        let left = library.toReview(note)
        if left.edits + left.conflicts == 0 {
            if let agent = note.agentName { AgentBadge(name: agent) }
        } else {
            let editor = note.updatedBy.agentName ?? note.agentName
            Button(action: review) {
                FlowLayout(spacing: 10, minLineHeight: 22) {
                    if let editor { AgentBadge(name: editor, label: left.edits > 0 && note.updatedBy.agentName != nil ? "Edited by \(editor)" : nil) }
                    // Where the whole of it would be cut off, one count.
                    ViewThatFits(in: .horizontal) {
                        ForEach([false, true], id: \.self) { Text(HistoryWords.toReview(left, short: $0) ?? "") }
                    }
                    .fontWeight(.semibold).foregroundStyle(editor.map(AgentStyle.text) ?? Palette.textButton)
                }
                .contentShape(Rectangle().inset(by: -10))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens History")
        }
    }

    private func date(_ note: Note) -> String {
        let c = library.calendar
        guard isNight else { return "Edited " + DayText.edited(note.editedAt, today: library.today, calendar: c) }
        let day = DayText.edited(note.createdAt, today: library.today, calendar: c), time = DayText.time(note.createdAt)
        return day == time ? time : "\(day), \(time)"
    }

    private func linked(_ todos: [Todo], _ note: Note) -> some View {
        VStack(spacing: 0) {
            ForEach(todos) { todo in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    TodoCheckbox(state: todo.state, size: 20) { model.toggleDone(todo.id) }.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 4 }
                    Button { model.reveal(todo.id) } label: {
                        HStack {
                            Text(todo.title.isEmpty ? "New To-Do" : todo.title).foregroundStyle(todo.isDone ? Palette.muted : Palette.ink).multilineTextAlignment(.leading)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.vertical, 9)
                .contextMenu { Button("Remove Link", systemImage: "xmark") { library.unlink(note.ref, todo.ref, undo: model.undo) } }
            }
        }
        .type(16)
        .padding(.horizontal, 14).padding(.vertical, 3)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.tray))
    }
}

/// Said once, in plain words, when two devices changed the same lines.
private struct ConflictBanner: View {
    let editor: NoteEditor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("You changed this note here while it was changed somewhere else. You’re looking at the other version.")
                .font(.subheadline).foregroundStyle(Palette.ink)
            FlowLayout(spacing: 8, lineSpacing: 8) {
                Button("Keep Mine") { editor.keepMine() }.buttonStyle(.borderedProminent)
                Button("Keep This One") { editor.session.keepTheirs() }.buttonStyle(.bordered)
            }
            .buttonBorderShape(.capsule).font(.subheadline.weight(.semibold))
        }
        .padding(14)
        .frame(maxWidth: 560, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            shape.fill(Palette.card).shadow(color: .black.opacity(0.12), radius: 12, y: 5)
            shape.strokeBorder(Palette.rim, lineWidth: 0.5)
        }
        .padding(.horizontal, 16).padding(.bottom, 10)
        .accessibilityElement(children: .contain)
    }
}
