import BureauCore
import BureauKit
import SwiftUI

/// One list as Things shows it: a big title, then its sections (This Evening, headings, Upcoming's days), rows that
/// open in place as cards, and in Today the agents' suggestions at the bottom.
struct TodoListView: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @FocusState private var listFocused: Bool

    var body: some View {
        let content = model.content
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

                if !content.projects.isEmpty {
                    ForEach(content.projects) { p in
                        ProjectLinkRow(project: p, model: model)
                            .padding(.top, 2).padding(.bottom, p.id == content.projects.last?.id ? 14 : 2)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                            .plainRow()
                    }
                }

                ForEach(content.sections) { section in
                    if let header = SectionHeader.make(section, list: model.list) {
                        SectionHeaderRow(header: header, section: section, model: model)
                            .padding(.top, header.topPadding).padding(.bottom, header.divided ? 4 : 2)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                            .plainRow()
                    }
                    ForEach(section.todos) { todo in
                        TodoRowContainer(todo: todo, model: model, inset: inset, trail: trail)
                    }
                    .dropDestination(for: TodoDrag.self) { items, index in
                        model.drop(items.flatMap(\.ids), into: section.kind, at: index)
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

                if isEmpty(content) {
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

                Color.clear.frame(height: 40).plainRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .environment(\.defaultMinListRowHeight, 1)
            .focused($listFocused)
            .contextMenu(forSelectionType: UUID.self) { ids in
                TodoContextMenu(ids: Array(ids), model: model)
            } primaryAction: { ids in
                if ids.count == 1, let id = ids.first { model.open(id) }
            }
            .onDeleteCommand { if !model.isEditing { model.delete() } }
            .onChange(of: model.selection) { _, new in
                guard !new.isEmpty else { return }
                if let open = model.expanded, !new.contains(open) { model.expanded = nil }
                if model.draft != nil { model.commitDraft() }
            }
            .onChange(of: model.listFocusRequest) { listFocused = true }
            .onAppear { listFocused = true }
        }
        .modifier(RowPopoverHost(model: model))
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
struct ListHeader: View {
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @State private var title = ""
    @State private var notes = ""
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                icon
                if editableRef != nil {
                    TextField("Title", text: $title)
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
                if model.list == .logbook || model.list == .trash { EmptyView() }
            }
            if case .project = model.list {
                TextField("Notes", text: $notes, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .lineLimit(1...12)
                    .padding(.leading, 32)
                    .onSubmit(commitNotes)
                    .onDisappear(perform: commitNotes)
            }
        }
        .onAppear(perform: load)
        .onChange(of: library.snapshot) { if !titleFocused { load() } }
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

    private func load() {
        switch model.list {
        case .project(let id):
            let p = library.snapshot.project(id)
            title = p?.title ?? ""
            notes = p?.notes ?? ""
        case .area(let id):
            title = library.snapshot.area(id)?.title ?? ""
        default: break
        }
    }

    private func focusIfRenaming() {
        guard let r = model.renaming, r == editableRef else { return }
        model.renaming = nil
        titleFocused = true
    }

    private func commitTitle() {
        guard let ref = editableRef else { return }
        let t = title.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty else { load(); return }
        library.rename(ref, t, undo: undoManager)
    }

    private func commitNotes() {
        guard case .project(let id) = model.list, let p = library.snapshot.project(id), p.notes != notes else { return }
        library.set(p.ref, ["notes": notes.isEmpty ? nil : .string(notes)], undo: undoManager, action: "Change Notes")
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
            Label { Text(header.title) } icon: { Image(systemName: symbol).foregroundStyle(.secondary) }
                .font(.system(size: 14, weight: .semibold))
        case .logbook:
            Text(header.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.secondary)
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

/// A project listed inside an area or Someday: its pie and name, opening it on click.
private struct ProjectLinkRow: View {
    let project: Project
    let model: WindowModel
    @Environment(Library.self) private var library

    var body: some View {
        let progress = library.progress(of: project.id)
        Button {
            model.go(to: .project(project.id))
        } label: {
            HStack(spacing: 10) {
                ProgressPie(done: progress.done, total: progress.total)
                    .frame(width: 15, height: 15)
                Text(project.title)
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                if progress.total > progress.done {
                    Text("\(progress.total - progress.done)").foregroundStyle(.tertiary).monospacedDigit()
                }
            }
            .padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: TodoDrag.self) { items, _ in model.drop(items.flatMap(\.ids), onSidebar: .project(project.id)) }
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
        case .area: "No to-dos or projects here yet."
        case .project: "No to-dos in this project yet."
        }
    }
}
