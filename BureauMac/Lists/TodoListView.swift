import BureauCore
import BureauKit
import SwiftUI

/// One list as Things shows it: a big title, then its sections (This Evening, headings, Upcoming's days), rows that
/// open in place as cards, and in Today the agents' suggestions at the bottom.
struct TodoListView: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var listFocused: Bool
    /// Today's tag filter: nil shows everything.
    @State private var tagFilter: String?
    /// A project's end: its logged to-dos shown, its later ones hidden.
    @State private var showLogged = false
    @State private var hideLater = false
    /// All Projects' groups whose later or logged projects are shown, by area (nil for no area).
    @State private var showLaterProjects: Set<UUID?> = []
    @State private var showLoggedProjects: Set<UUID?> = []

    var body: some View {
        // The Logbook's finished projects and Upcoming's scheduled ones are rows among the days, as in Things.
        let dated = library.addingDatedProjects(to: model.content, of: model.list)
        // Today and Deadlines filter by tag, as in Things.
        let tags = model.list == .today || model.list == .deadlines ? TodoListView.tags(in: dated.content) : []
        let filter = tagFilter.flatMap { tags.contains($0) ? $0 : nil }
        let content = shown(dated.content, tag: filter)
        let trashedLists = model.list == .trash ? library.trashedLists() : []
        let projectID: UUID? = { if case .project(let p) = model.list { p } else { nil } }()
        GeometryReader { geo in
            // The mockups' column: 44pt in from the pane, checkboxes 8pt further, at most ~620pt wide.
            let inset = TodoListView.leading
            let trail = TodoListView.trailing(width: geo.size.width)
            List(selection: $model.selection) {
                ListHeader(model: model)
                    .background(TableHighlightOff())
                    .padding(.top, 14).padding(.bottom, 10)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset - 8, bottom: 0, trailing: trail))
                    .plainRow()

                if !tags.isEmpty {
                    TagFilterBar(tags: tags, selection: $tagFilter)
                        .padding(.bottom, 8)
                        .listRowInsets(EdgeInsets(top: 0, leading: inset - 2, bottom: 0, trailing: trail))
                        .plainRow()
                }

                if !content.projects.isEmpty {
                    ForEach(content.projects) { p in
                        ProjectLinkRow(project: p, model: model)
                            .padding(.top, 2).padding(.bottom, p.id == content.projects.last?.id ? 14 : 2)
                            .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                            .plainRow()
                    }
                }

                if model.list == .allProjects {
                    allProjects(inset: inset, trail: trail)
                }

                // Deleted projects, areas and headings, above the Trash's to-dos.
                ForEach(trashedLists) { l in
                    TrashedListRow(list: l, model: model)
                        .listRowInsets(EdgeInsets(top: 0, leading: inset - 8, bottom: 0, trailing: trail))
                        .listRowSeparator(.hidden)
                }

                ForEach(content.sections) { section in
                    if let header = SectionHeader.make(section, list: model.list) {
                        SectionHeaderRow(header: header, section: section, model: model)
                            .padding(.top, header.topPadding).padding(.bottom, header.divided ? 4 : 2)
                            .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                            .plainRow()
                    }
                    ForEach(dated.projects[section.kind] ?? []) { p in
                        DatedProjectRow(project: p, list: model.list, model: model)
                            .listRowInsets(EdgeInsets(top: 0, leading: inset - 8, bottom: 0, trailing: trail))
                            .plainRow()
                    }
                    ForEach(section.todos) { todo in
                        TodoRowContainer(todo: todo, model: model, inset: inset, trail: trail)
                    }
                    .dropDestination(for: TodoDrag.self) { items, index in
                        model.drop(items.flatMap(\.ids), into: section.kind, at: todoIndex(forRow: index, in: section))
                    }
                    if let draft = model.draft, draft.section == section.kind {
                        // The new to-do shows below the one it follows, or at the end of its section.
                        if draft.after == nil || !section.todos.contains(where: { $0.id == draft.after }) {
                            draftRow(inset: inset, trail: trail)
                        }
                    }
                }

                if let draft = model.draft, !content.sections.contains(where: { $0.kind == draft.section }) {
                    draftRow(inset: inset, trail: trail)
                }

                if let projectID {
                    projectEnd(projectID, inset: inset, trail: trail)
                }

                if isEmpty(content) && trashedLists.isEmpty && dated.projects.isEmpty && (model.list != .allProjects || library.snapshot.projects.isEmpty) {
                    EmptyListView(list: model.list)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 70)
                        .plainRow()
                }

                if model.list == .today, !content.suggested.isEmpty {
                    SuggestionsTray(todos: content.suggested, model: model)
                        .padding(.top, 12).padding(.bottom, 30)
                        .listRowInsets(EdgeInsets(top: 0, leading: inset - 8, bottom: 0, trailing: trail))
                        .plainRow()
                }

                Color.clear.frame(height: SelectionBar.clearance).plainRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .environment(\.defaultMinListRowHeight, 1)
            .focused($listFocused)
            .contextMenu(forSelectionType: UUID.self) { ids in
                TodoContextMenu(ids: Array(ids), model: model)
            } primaryAction: { ids in
                if ids.count == 1, let id = ids.first, !trashedLists.contains(where: { $0.id == id }) { model.open(id) }
            }
            .onCopyCommand { model.copyTodos(); return [] }
            .onCutCommand { model.cutTodos(); return [] }
            .onPasteCommand(of: [.plainText, .utf8PlainText]) { _ in model.pasteTodos() }
            .onDeleteCommand {
                guard !model.isEditing else { return }
                if model.list == .trash { model.askToDeleteImmediately(Array(model.selection)) } else { model.delete() }
            }
            .onChange(of: model.selection) { _, new in
                guard !new.isEmpty else { return }
                if let open = model.expanded, !new.contains(open) { model.expanded = nil }
                if model.draft != nil { model.commitDraft() }
            }
            .onChange(of: RowFilter(tag: filter, hidesLater: hidesLater, today: library.today), initial: true) { _, f in
                model.session.shows = f.shows
            }
            .onChange(of: model.listFocusRequest) { listFocused = true }
            .onAppear { listFocused = true }
            // Rows moving, arriving and leaving, sections coming and going, and new to-dos' cards, all animate; the
            // list itself appearing doesn't. A to-do's card animates from `WindowModel.expanded`.
            .animation(Motion.rows(reduce: reduceMotion),
                       value: ListLayoutKey(content, projects: (trashedLists.map(\.id) + dated.projects.values.flatMap { $0.map(\.id) }).sorted { $0.uuidString < $1.uuidString }))
            .animation(Motion.card(reduce: reduceMotion), value: model.draft.map { DraftSpot(section: $0.section, after: $0.after) })
        }
        .modifier(RowPopoverHost(model: model))
    }

    /// The list as filtered here: Today by tag, a project without its later to-dos when they're hidden.
    private func shown(_ content: ListContent, tag: String?) -> ListContent {
        var c = content
        let filter = RowFilter(tag: tag, hidesLater: hidesLater, today: library.today)
        for i in c.sections.indices { c.sections[i].todos.removeAll { !filter.shows($0) } }
        if tag != nil { c.sections.removeAll { $0.kind != .plain && $0.todos.isEmpty } }
        if hidesLater { c.sections.removeAll { $0.kind == ListSection.projectSomeday } }
        return c
    }

    private var hidesLater: Bool { if case .project = model.list { hideLater } else { false } }

    /// Which to-dos are shown. The session has it too (`ListSession.shows`), so a drop lands among the rows on screen.
    struct RowFilter: Equatable {
        var tag: String?
        var hidesLater: Bool
        var today: Day

        func shows(_ t: Todo) -> Bool {
            if let tag, !t.tags.contains(tag) { return false }
            return !(hidesLater && t.isOpen && (t.when.map { $0 > today } ?? false))
        }
    }

    /// The tags on Today's rows, in the order they first appear.
    static func tags(in content: ListContent) -> [String] {
        var seen: [String] = []
        for t in content.allTodos { for tag in t.tags where !seen.contains(tag) { seen.append(tag) } }
        return seen
    }

    /// The end of a project, as in Things: its logged to-dos when shown, then small grey buttons to show or hide
    /// them and to hide the to-dos for later.
    @ViewBuilder
    private func projectEnd(_ id: UUID, inset: CGFloat, trail: CGFloat) -> some View {
        let logged = showLogged ? library.logged(inProject: id) : []
        let loggedCount = library.loggedCount(inProject: id)
        let hasLater = !library.later(inProject: id).isEmpty || model.content.sections.contains { $0.kind == ListSection.projectSomeday }
        if !logged.isEmpty {
            ForEach(logged) { t in
                TodoRow(todo: t, list: .logbook, model: model)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset - 8, bottom: 0, trailing: trail))
                    .listRowSeparator(.hidden)
            }
        }
        if loggedCount > 0 || hasLater {
            HStack(spacing: 14) {
                if loggedCount > 0 {
                    Button(showLogged ? "Hide logged items" : "Show \(loggedCount) logged item\(loggedCount == 1 ? "" : "s")") {
                        showLogged.toggle()
                    }
                }
                if hasLater {
                    Button(hideLater ? "Show later items" : "Hide later items") { hideLater.toggle() }
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Palette.muted)
            .padding(.top, 14)
            .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
            .plainRow()
        }
    }

    /// All Projects, as in Things: each area's open projects under its name, then those in no area, with buttons to
    /// show the ones for later and the logged ones.
    @ViewBuilder
    private func allProjects(inset: CGFloat, trail: CGFloat) -> some View {
        let groups = library.projectGroups()
        ForEach(groups) { group in
            if let area = group.area {
                Label { Text(area.title) } icon: { Image(systemName: areaSymbol(area.title)).foregroundStyle(.secondary) }
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 6)
                    .overlay(alignment: .bottom) { Rectangle().fill(Palette.separator).frame(height: 1) }
                    .padding(.top, group.id == groups.first?.id ? 4 : 22).padding(.bottom, 4)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                    .plainRow()
            } else if group.id != groups.first?.id {
                Color.clear.frame(height: 18).plainRow()
            }
            let later = showLaterProjects.contains(group.id) ? group.later : []
            let logged = showLoggedProjects.contains(group.id) ? group.logged : []
            ForEach(group.active + later + logged) { p in
                ProjectLinkRow(project: p, model: model, detailed: true)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                    .plainRow()
            }
            if !group.later.isEmpty || !group.logged.isEmpty {
                HStack(spacing: 14) {
                    if !group.later.isEmpty {
                        let n = group.later.count
                        Button(showLaterProjects.contains(group.id) ? "Hide later projects"
                               : "Show \(n) later project\(n == 1 ? "" : "s")") { showLaterProjects.formSymmetricDifference([group.id]) }
                    }
                    if !group.logged.isEmpty {
                        Button(showLoggedProjects.contains(group.id) ? "Hide logged projects" : "Show logged projects") {
                            showLoggedProjects.formSymmetricDifference([group.id])
                        }
                    }
                }
                .buttonStyle(.plain)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Palette.muted)
                .padding(.top, 6)
                .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                .plainRow()
            }
        }
    }

    /// A drop's index counts the rows the section's `ForEach` made, which include a new to-do's card when it's typed
    /// below one of them; the model wants the index among the to-dos alone.
    private func todoIndex(forRow index: Int, in section: ListSection) -> Int {
        guard let d = model.draft, d.section == section.kind, let after = d.after,
              let a = section.todos.firstIndex(where: { $0.id == after }) else { return index }
        // The draft is the row at a + 1; rows below it are one further down than their to-dos.
        return index > a + 1 ? index - 1 : index
    }

    private func draftRow(inset: CGFloat, trail: CGFloat) -> some View {
        DraftCard(model: model)
            .padding(.top, 6).padding(.bottom, 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset - 14, bottom: 0, trailing: trail))
            .plainRow()
    }

    static let leading: CGFloat = 44
    static func trailing(width: CGFloat) -> CGFloat { max(40, width - 44 - 620) }

    private func isEmpty(_ content: ListContent) -> Bool {
        if model.draft != nil || !content.projects.isEmpty { return false }
        if model.list == .upcoming { return false }
        return content.allTodos.isEmpty && content.suggested.isEmpty
    }
}

extension View {
    /// A list row with no separator, highlight or selection: headers, the tray, the empty state.
    func plainRow() -> some View {
        listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .selectionDisabled()
    }
}

/// A to-do in the list: a row, or its open card. A new to-do typed just below it follows it.
struct TodoRowContainer: View {
    let todo: Todo
    let model: WindowModel
    let inset: CGFloat
    let trail: CGFloat

    var body: some View {
        if model.expanded == todo.id {
            TodoCard(todo: todo, model: model)
                .padding(.top, 8).padding(.bottom, 10)
                .modifier(GrowFromRow(opening: model.cardOpened?.id == todo.id ? model.cardOpened : nil))
                .background(CardMarker())
                    .listRowInsets(EdgeInsets(top: 0, leading: inset - 14, bottom: 0, trailing: trail))
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .selectionDisabled()
        } else {
            TodoRow(todo: todo, list: model.list, model: model)
                .listRowInsets(EdgeInsets(top: 0, leading: inset - 8, bottom: 0, trailing: trail))
                .listRowSeparator(.hidden)
                .draggable(model.dragPayload(for: todo.id)) {
                    DragPreview(titles: model.dragPayload(for: todo.id).text)
                }
        }
        if model.draft?.after == todo.id, model.draft?.section == model.section(of: todo.id) {
            DraftCard(model: model)
                .padding(.top, 6).padding(.bottom, 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset - 14, bottom: 0, trailing: trail))
                .plainRow()
        }
    }
}

/// A card growing out of its row, as Things' does. The table puts the card in its row's place at full size, fading
/// rather than sliding (`FadeInPlace`), and slides the rows below down over about 0.25s; meanwhile the card is
/// uncovered from its row's height down to its own, so it seems to grow and push them. Driven by the time the card
/// opened rather than by an animation: a SwiftUI animation started as a table row appears never runs.
private struct GrowFromRow: ViewModifier {
    /// The card's opening, or nil to show it whole.
    let opening: CardOpening?
    @State private var finished = false

    /// Room around the card for its shadow.
    private static let shadow: CGFloat = 16

    func body(content: Content) -> some View {
        TimelineView(.animation(paused: opening == nil || finished)) { context in
            let p = progress(at: context.date)
            content.mask(alignment: .top) {
                GeometryReader { geo in
                    // The card's visible bottom keeps pace with the rows below: its row's height, plus the share of
                    // the extra height they have slid down so far.
                    let full = geo.size.height
                    let from = min(opening?.rowHeight ?? full, full)
                    Rectangle()
                        .frame(width: geo.size.width + 2 * GrowFromRow.shadow,
                               height: p >= 1 ? full + GrowFromRow.shadow : from + (full - from) * p)
                        .offset(x: -GrowFromRow.shadow)
                }
            }
        }
        .task(id: opening?.at) {
            finished = false
            guard let opening else { return }
            try? await Task.sleep(for: .seconds(max(0, Motion.cardSettles - Date().timeIntervalSince(opening.at))))
            finished = true
        }
    }

    private func progress(at date: Date) -> CGFloat {
        guard let opening, !finished else { return 1 }
        return Motion.cardProgress(date.timeIntervalSince(opening.at))
    }
}

/// Shows a row's When, Move or other popover from outside the `List`. Anchored inside a selected row, a popover is
/// torn down as soon as it takes focus, because the table redraws the row; so rows report where they are and the popover
/// is anchored on a clear view over that spot instead.
struct RowPopoverHost: ViewModifier {
    let model: WindowModel

    func body(content: Content) -> some View {
        let request = model.expanded == nil ? model.popover : nil
        content.overlay(alignment: .topLeading) {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    ViewProbe { [model] in model.popoverHost = WeakView($0) }
                    if let request, let rect = model.anchorRect(for: request.anchor) {
                        // Below the row, under the start of its title, where the list's content column begins.
                        let column = TodoListView.leading
                        Color.clear
                            .frame(width: 40, height: rect.height)
                            .popover(isPresented: Binding(get: { true }, set: { [model] in if !$0, model.popover == request { model.popover = nil } }),
                                     arrowEdge: .bottom) {
                                EditorPopoverContent(kind: request.kind, model: model)
                            }
                            .id(request)
                            .padding(.leading, column + 60)
                            .padding(.top, max(0, rect.minY))
                    }
                }
            }
            .allowsHitTesting(false)
        }
    }
}

/// Hands its AppKit view to `found` whenever it's in a window, to measure where SwiftUI put something.
struct ViewProbe: NSViewRepresentable {
    let found: (NSView) -> Void

    func makeNSView(context: Context) -> NSView { Probe(found: found) }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let probe = nsView as? Probe else { return }
        probe.found = found
        if probe.window != nil { found(probe) }
    }

    final class Probe: NSView {
        var found: (NSView) -> Void
        init(found: @escaping (NSView) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError() }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { found(self) }
        }
    }
}

final class WeakView {
    weak var view: NSView?
    init(_ view: NSView) { self.view = view }
}

extension WindowModel {
    /// A row's rectangle relative to the popover host, top-left origin, measured now.
    func anchorRect(for id: UUID) -> CGRect? {
        guard let row = rowViews[id]?.view, let host = popoverHost?.view, row.window != nil, row.window === host.window else { return nil }
        let r = row.convert(row.bounds, to: nil)
        let h = host.convert(host.bounds, to: nil)
        return CGRect(x: r.minX - h.minX, y: h.maxY - r.maxY, width: r.width, height: r.height)
    }
}

private struct DragPreview: View {
    let titles: String

    var body: some View {
        let lines = titles.split(separator: "\n")
        HStack(spacing: 8) {
            Image(systemName: "square")
            Text(lines.count > 1 ? "\(lines.count) To-Dos" : titles)
                .lineLimit(1)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }
}

// MARK: Header

/// The page title: the list's icon and name. Projects and areas edit their name in place; projects show their pie,
/// a menu, and their notes.
///
/// The title and notes are written to the record they were loaded from, never to whichever list is shown when they're
/// saved, and only when they were typed in: a change from another device updates a field I haven't touched, and never
/// replaces one I'm typing in.
struct ListHeader: View {
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    /// The project or area the fields were loaded from.
    @State private var loaded: RecordRef?
    @State private var title = ""
    @State private var notes = ""
    @State private var titleEdited = false
    @State private var notesEdited = false
    @FocusState private var titleFocused: Bool
    @FocusState private var notesFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                icon
                if editableRef != nil {
                    TextField("Title", text: Binding(get: { title }, set: { title = $0; titleEdited = true }))
                        .textFieldStyle(.plain)
                        .font(.system(size: 26, weight: .bold))
                        .focused($titleFocused)
                        .onSubmit { commitTitle(); model.listFocusRequest += 1 }
                        .onChange(of: titleFocused) { _, focused in if !focused { commitTitle() } }
                } else {
                    Text(model.list.title(in: library.snapshot))
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(Palette.ink)
                }
                Spacer()
                if case .project(let p) = model.list { projectMenu(p) }
                if model.list == .trash {
                    // As in Things: the Trash's header has its Empty Trash button.
                    Button("Empty Trash") { model.askToEmptyTrash() }
                        .controlSize(.regular)
                        .disabled(!model.canEmptyTrash)
                }
            }
            if case .project = model.list {
                TextField("Notes", text: Binding(get: { notes }, set: { notes = $0; notesEdited = true }), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...12)
                    .padding(.leading, 32)
                    .focused($notesFocused)
                    .onSubmit(commitNotes)
                    .onChange(of: notesFocused) { _, focused in if !focused { commitNotes() } }
            }
        }
        .onAppear(perform: load)
        .onDisappear { commitTitle(); commitNotes() }
        .onChange(of: library.snapshot) { load() }
        .onChange(of: model.list) { load() }
        .onChange(of: model.renaming) { focusIfRenaming() }
        .task { focusIfRenaming() }
    }

    private var editableRef: RecordRef? {
        switch model.list {
        case .project(let id): RecordRef(.project, id)
        case .area(let id): RecordRef(.area, id)
        default: nil
        }
    }

    @ViewBuilder private var icon: some View {
        switch model.list {
        case .project(let p):
            let progress = library.progress(of: p)
            ProgressPie(done: progress.done, total: progress.total)
                .frame(width: 22, height: 22)
        default:
            Image(systemName: model.list.titleSymbol)
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(model.list.tint)
                .frame(width: 22, height: 22)
        }
    }

    private func projectMenu(_ id: UUID) -> some View {
        Menu {
            Button("Complete Project") { model.completeProject(id) }
            Button("New Heading") { model.newHeading() }
            Divider()
            Button("Someday") { library.set(RecordRef(.project, id), ["when": "someday"], undo: undoManager, action: "Change When") }
            Button("Anytime") { library.set(RecordRef(.project, id), ["when": nil], undo: undoManager, action: "Change When") }
            Divider()
            Button("Delete Project", role: .destructive) { model.deleteList(RecordRef(.project, id)) }
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Project Actions")
    }

    /// Fills the fields I haven't typed in from the record. Showing another list saves what was typed for the one
    /// before, then starts afresh.
    private func load() {
        if loaded != editableRef {
            commitTitle()
            commitNotes()
            loaded = editableRef
            titleEdited = false
            notesEdited = false
        }
        guard let ref = loaded else { return }
        let s = library.snapshot
        switch ref.type {
        case .project:
            guard let p = s.project(ref.id) else { return }
            if !titleEdited { title = p.title }
            if !notesEdited { notes = p.notes }
        case .area:
            guard let a = s.area(ref.id) else { return }
            if !titleEdited { title = a.title }
        default: break
        }
    }

    private func focusIfRenaming() {
        guard let r = model.renaming, r == editableRef else { return }
        model.renaming = nil
        titleFocused = true
    }

    private func commitTitle() {
        guard titleEdited, let ref = loaded else { return }
        titleEdited = false
        let s = library.snapshot
        let current = ref.type == .project ? s.project(ref.id)?.title : s.area(ref.id)?.title
        guard let current else { return }
        let t = title.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            if loaded == editableRef { title = current }
            return
        }
        if t != current { library.rename(ref, t, undo: undoManager) }
    }

    private func commitNotes() {
        guard notesEdited, let ref = loaded, ref.type == .project else { return }
        notesEdited = false
        guard let p = library.snapshot.project(ref.id), p.notes != notes else { return }
        library.set(ref, ["notes": notes.isEmpty ? .null : .string(notes)], undo: undoManager, action: "Change Notes")
    }
}

// MARK: Sections

struct SectionHeader {
    enum Style { case evening, heading, day(number: Int, words: String), month, group(symbol: String), logbook }
    var title: String
    var style: Style
    var topPadding: CGFloat
    /// Headings and days get a rule under them; This Evening doesn't.
    var divided: Bool { if case .evening = style { false } else { true } }

    static func make(_ section: ListSection, list: ListID) -> SectionHeader? {
        let cal = Calendar.current
        let today = Day.today()
        switch section.kind {
        case .plain: return nil
        case .evening: return SectionHeader(title: "This Evening", style: .evening, topPadding: 10)
        case .heading: return SectionHeader(title: section.title ?? "", style: .heading, topPadding: 24)
        case .day(let d):
            if list == .logbook { return SectionHeader(title: DayText.logbook(d, today: today, calendar: cal), style: .logbook, topPadding: 20) }
            return SectionHeader(title: "", style: .day(number: d.day, words: DayText.upcomingWeekday(d, today: today, calendar: cal)), topPadding: 18)
        case .later: return SectionHeader(title: section.title ?? "", style: .month, topPadding: 26)
        case .project: return SectionHeader(title: section.title ?? "", style: .group(symbol: "circle"), topPadding: 22)
        case .area: return SectionHeader(title: section.title ?? "", style: .group(symbol: areaSymbol(section.title ?? "")), topPadding: 22)
        }
    }
}

/// A section's header row. Dropping to-dos on it moves them into the section, which is how an empty Upcoming day or
/// heading takes them.
private struct SectionHeaderRow: View {
    let header: SectionHeader
    let section: ListSection
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @State private var targeted = false
    @State private var editing = false
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        label
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, header.divided ? 6 : 0)
            .overlay(alignment: .bottom) { if header.divided { Rectangle().fill(Palette.separator).frame(height: 1) } }
        .background(RoundedRectangle(cornerRadius: 6).fill(targeted ? Color.accentColor.opacity(0.18) : .clear).padding(-4))
        .contentShape(Rectangle())
        .dropDestination(for: TodoDrag.self) { items, _ in
            model.drop(items.flatMap(\.ids), into: section.kind, at: 0)
        } isTargeted: { targeted = $0 }
        .modifier(HeadingActions(section: section, model: model, rename: beginRename))
        .onChange(of: model.renaming) { startRenameIfAsked() }
        .task { startRenameIfAsked() }
    }

    @ViewBuilder private var label: some View {
        switch header.style {
        case .evening:
            // This Evening, as in the mockups: a filled moon, primary text, no rule.
            HStack(spacing: 6) {
                Image(systemName: "moon.fill").font(.system(size: 11)).foregroundStyle(Palette.evening)
                Text(header.title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Palette.ink)
            }
        case .heading:
            if editing {
                TextField("Heading", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .focused($focused)
                    .onSubmit(commitRename)
                    .onChange(of: focused) { _, f in if !f { commitRename() } }
                    .onKeyPress(.escape) { editing = false; return .handled }
            } else {
                Text(header.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .onTapGesture(count: 2) { beginRename() }
            }
        case .day(let number, let words):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("\(number)").font(.system(size: 24, weight: .bold)).monospacedDigit()
                Text(words).font(.system(size: 14, weight: .semibold)).foregroundStyle(.secondary)
            }
        case .month:
            Text(header.title).font(.system(size: 20, weight: .bold))
        case .group(let symbol):
            // A project's or area's name opens it, as in Things.
            Button { if let target { model.go(to: target) } } label: {
                Label { Text(header.title) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
                    .font(.system(size: 14, weight: .semibold))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        case .logbook:
            Text(header.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }

    /// The project or area a group's header opens.
    private var target: ListID? {
        switch section.kind {
        case .project(let id): .project(id)
        case .area(let id): .area(id)
        default: nil
        }
    }

    private var headingID: UUID? { if case .heading(let id) = section.kind { id } else { nil } }

    private func beginRename() {
        text = header.title
        editing = true
        focused = true
    }

    private func startRenameIfAsked() {
        guard let r = model.renaming, r.type == .heading, r.id == headingID else { return }
        model.renaming = nil
        beginRename()
    }

    private func commitRename() {
        guard editing, let id = headingID else { return }
        editing = false
        let t = text.trimmingCharacters(in: .whitespaces)
        if !t.isEmpty { library.rename(RecordRef(.heading, id), t, undo: undoManager) }
    }
}

/// The context menu on a project's heading.
private struct HeadingActions: ViewModifier {
    let section: ListSection
    let model: WindowModel
    let rename: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    func body(content: Content) -> some View {
        if case .heading(let id) = section.kind {
            content.contextMenu {
                Button("Rename", action: rename)
                Button("Archive Heading") {
                    library.set(RecordRef(.heading, id), ["archived": true], undo: undoManager, action: "Archive Heading")
                }
                .disabled(section.todos.contains(where: \.isOpen))
                Divider()
                Button("Delete Heading", role: .destructive) {
                    undoManager?.beginUndoGrouping()
                    if case .project(let p) = model.list {
                        library.move(section.todos.map(\.id), to: .project(p), undo: undoManager)
                    }
                    library.delete(RecordRef(.heading, id), undo: undoManager)
                    undoManager?.endUndoGrouping()
                    undoManager?.setActionName("Delete Heading")
                }
            }
        } else {
            content
        }
    }
}

/// A project listed inside an area or Someday: its pie and name, opening it on click. All Projects' rows are
/// `detailed`, as in Things: a finished project's check, a notes glyph, and the open count in a small grey box.
private struct ProjectLinkRow: View {
    let project: Project
    let model: WindowModel
    var detailed = false
    @Environment(Library.self) private var library

    var body: some View {
        let progress = library.progress(of: project.id)
        let open = progress.total - progress.done
        Button {
            model.go(to: .project(project.id))
        } label: {
            HStack(spacing: 10) {
                ProjectStatusIcon(project: project, progress: progress)
                    .frame(width: 15, height: 15)
                Text(project.title.isEmpty ? "New Project" : project.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(project.isOpen ? Palette.ink : Palette.muted)
                    .lineLimit(1)
                if detailed, !project.notes.isEmpty {
                    Image(systemName: "note.text").font(.system(size: 11)).foregroundStyle(Palette.metaIcon).help("Has notes")
                }
                Spacer()
                if detailed {
                    if project.isOpen, open > 0 {
                        Text("\(open)")
                            .font(.system(size: 11, weight: .medium)).monospacedDigit()
                            .foregroundStyle(Palette.muted)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Palette.pill))
                    }
                } else if open > 0 {
                    Text("\(open)").foregroundStyle(.tertiary).monospacedDigit()
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: TodoDrag.self) { items, _ in model.drop(items.flatMap(\.ids), onSidebar: .project(project.id)) }
    }
}

/// A deleted project, area or heading in the Trash: its icon, its name and which it is.
private struct TrashedListRow: View {
    let list: TrashedList
    let model: WindowModel

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Palette.metaIcon)
                .frame(width: 18, height: 18)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                Text(list.title.isEmpty ? "New \(kind)" : list.title)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(1)
                    .frame(minHeight: 20)
                Text(kind).font(.system(size: 11)).foregroundStyle(Palette.muted)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .modifier(RowHighlight(selected: model.selection.contains(list.id)))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var kind: String {
        switch list.ref.type {
        case .area: "Area"
        case .heading: "Heading"
        default: "Project"
        }
    }

    private var symbol: String {
        switch list.ref.type {
        case .area: areaSymbol(list.title)
        case .heading: "text.line.first.and.arrowtriangle.forward"
        default: "circle"
        }
    }
}

/// A project among the Logbook's or Upcoming's days: finished ones checked off, scheduled ones with their pie, each
/// with its area. Clicking opens it.
private struct DatedProjectRow: View {
    let project: Project
    let list: ListID
    let model: WindowModel
    @Environment(Library.self) private var library

    var body: some View {
        let progress = library.progress(of: project.id)
        Button {
            model.go(to: .project(project.id))
        } label: {
            HStack(alignment: .top, spacing: 10) {
                ProjectStatusIcon(project: project, progress: progress)
                    .frame(width: 16, height: 16)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(project.title.isEmpty ? "New Project" : project.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(project.isOpen ? Palette.ink : Palette.muted)
                        .lineLimit(1)
                        .frame(minHeight: 20)
                    if let a = library.snapshot.area(project.area) {
                        Label(a.title, systemImage: areaSymbol(a.title))
                            .labelStyle(.tightIcon)
                            .font(.system(size: 11))
                            .foregroundStyle(Palette.muted)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Project \(project.title)")
    }
}

/// A project's icon in a row: its pie while open, checked or crossed once finished.
private struct ProjectStatusIcon: View {
    let project: Project
    let progress: (done: Int, total: Int)

    var body: some View {
        switch project.status {
        case .completed:
            Circle().fill(Palette.blue)
                .overlay(Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white))
        case .canceled:
            Circle().strokeBorder(Palette.checkBorder, lineWidth: 1.5)
                .overlay(Image(systemName: "xmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(Palette.checkBorder))
        case .open: ProgressPie(done: progress.done, total: progress.total)
        }
    }
}

/// Today's tag filter, as in Things: All, then a chip per tag on the list's rows.
private struct TagFilterBar: View {
    let tags: [String]
    @Binding var selection: String?

    var body: some View {
        HStack(spacing: 6) {
            chip("All", on: selection == nil) { selection = nil }
            ForEach(tags, id: \.self) { tag in
                chip(tag, on: selection == tag) { selection = selection == tag ? nil : tag }
            }
        }
    }

    private func chip(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(on ? Color.white : Palette.muted)
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Capsule().fill(on ? Palette.metaIcon : Palette.pill))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Empty states

struct EmptyListView: View {
    let list: ListID

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: list.emptySymbol)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(.quaternary)
            Text(list.emptyText)
                .font(.callout)
                .foregroundStyle(.tertiary)
        }
    }
}

private extension ListID {
    var emptySymbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "star"
        case .upcoming: "calendar"
        case .anytime: "square.stack"
        case .someday: "archivebox"
        case .logbook: "checkmark.square"
        case .trash: "trash"
        case .allProjects: "circle.grid.2x1"
        case .deadlines: "flag"
        case .repeating: "repeat"
        case .area: "square.stack"
        case .project: "circle.dashed"
        }
    }

    var emptyText: String {
        switch self {
        case .inbox: "Your Inbox is empty."
        case .today: "Nothing planned for today."
        case .upcoming: "Nothing scheduled."
        case .anytime: "Nothing to do right now."
        case .someday: "Nothing set aside for someday."
        case .logbook: "Completed to-dos will appear here."
        case .trash: "Trash is empty."
        case .allProjects: "No projects yet."
        case .deadlines: "No to-dos with deadlines."
        case .repeating: "No repeating to-dos."
        case .area: "No to-dos or projects here yet."
        case .project: "No to-dos in this project yet."
        }
    }
}
