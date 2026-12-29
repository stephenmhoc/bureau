import BureauCore
import BureauKit
import SwiftUI

/// The sidebar: the system's, laid out as Things': Inbox, then Today to Anytime, then Logbook and Trash, then the notes
/// with their folders, then projects with no area, then each area in bold with its projects lined up under it. What's
/// under All Notes or an area is hidden and shown by the chevron at its right. Rows take dropped to-dos, and any of them
/// can be dragged to another place, which only this Mac remembers; a project dragged under another area moves there. The
/// sync status and a New List button sit at the bottom.
struct SidebarView: View {
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What's folded, kept per window across launches.
    @SceneStorage("sidebar.collapsedAreas") private var stored = ""

    private var selection: Binding<ListID?> {
        Binding(get: { model.isSearching ? nil : model.list },
                set: { if let id = $0 { model.go(to: id) } })
    }

    private var folded: Set<ListID> { FoldedLists(stored).lists }

    private func fold(_ id: ListID, _ hides: Bool) {
        withAnimation(Motion.rows(reduce: reduceMotion)) {
            var f = FoldedLists(stored)
            if hides { f.lists.insert(id) } else { f.lists.remove(id) }
            stored = f.stored(in: library.snapshot)
        }
    }

    var body: some View {
        let s = library.snapshot
        let outline = SidebarOutline(s, arrangement: SidebarOrder.shared.arrangement, collapsed: folded, trash: true)
        List(selection: selection) {
            ForEach(outline.rows, id: \.self) { r in
                if case .list(let id, let under) = r {
                    row(id, in: s, folds: outline.hasFolded(id)).padding(.leading, under == .notes ? 14 : 0)
                } else {
                    // The system makes it a full row high.
                    Color.clear.frame(height: 1).selectionDisabled().moveDisabled(true).accessibilityHidden(true)
                }
            }
            .onMove { from, to in
                if let i = from.first, let move = outline.move(from: i, to: to) { SidebarOrder.shared.apply(move, in: library, undo: undoManager) }
            }
        }
        .listStyle(.sidebar)
        // The arrows hide and show what's under the selected area or All Notes, as in any outline.
        .onKeyPress(.leftArrow) { foldSelected(true, outline) }
        .onKeyPress(.rightArrow) { foldSelected(false, outline) }
        // As in Things, double-clicking a list opens it in a window of its own.
        .contextMenu(forSelectionType: ListID.self) { ids in
            if let id = ids.first { menu(for: id, outline) }
        } primaryAction: { ids in
            for id in ids { openInNewWindow(id) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    private func foldSelected(_ hides: Bool, _ outline: SidebarOutline) -> KeyPress.Result {
        guard let id = selection.wrappedValue, outline.hasFolded(id) == !hides else { return .ignored }
        fold(id, hides)
        return .handled
    }

    @ViewBuilder private func row(_ id: ListID, in s: LibrarySnapshot, folds: Bool?) -> some View {
        switch id {
        case .project(let p): if let p = s.project(p) { projectRow(p) }
        case .area(let a): if let a = s.area(a) { areaRow(a, folds) }
        case .notes: allNotesRow(folds)
        default: row(id)
        }
    }

    // MARK: Rows

    private func row(_ id: ListID) -> some View {
        let title = id.title(in: library.snapshot)
        return SidebarRow(title: title.isEmpty ? "New Folder" : title, selected: selection.wrappedValue == id) { icon(id) } trailing: { counts(id) }
            .tag(id)
            .modifier(SidebarDrop(model: model, target: id))
    }

    private func icon(_ id: ListID) -> some View {
        Image(systemName: id.symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(id.tint)
            .frame(width: 16)
    }

    /// Clicked while it's the list shown, it hides or shows the folders.
    private func allNotesRow(_ folds: Bool?) -> some View {
        FoldingRow(title: "All Notes", what: "Folders", selected: selection.wrappedValue == .notes, foldsWhenClickedAgain: true, folds: folds) { fold(.notes, $0) } icon: { icon(.notes) }
            trailing: { counts(.notes) }
            .tag(ListID.notes)
            .modifier(SidebarDrop(model: model, target: .notes))
    }

    @ViewBuilder private func counts(_ id: ListID) -> some View {
        switch id {
        case .inbox:
            let n = library.badge(.inbox)
            if n > 0 { count(n) }
        case .today:
            let n = library.badge(.today)
            let due = library.list(.today).allTodos.filter { $0.isOpen && ($0.deadline.map { $0 <= library.today } ?? false) }.count
            HStack(spacing: 6) {
                if due > 0 {
                    // Things' red badge, only while a deadline is due.
                    Text("\(due)")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 18, minHeight: 16)
                        .background(Capsule().fill(Palette.due))
                        .help("\(due) deadline\(due == 1 ? "" : "s") due")
                }
                if n > 0 { count(n) }
            }
        case .notes, .folder:
            let n = library.snapshot.noteCount(in: id)
            if n > 0 { count(n) }
        default:
            EmptyView()
        }
    }

    private func count(_ n: Int) -> some View {
        Text("\(n)").font(.system(size: 12)).foregroundStyle(Palette.muted).monospacedDigit()
    }

    private func projectRow(_ p: Project) -> some View {
        let progress = library.progress(of: p.id)
        return SidebarRow(title: p.title.isEmpty ? "New Project" : p.title, selected: selection.wrappedValue == .project(p.id)) {
            ProgressPie(done: progress.done, total: progress.total, lineWidth: 1.6)
                .frame(width: 13, height: 13)
                .frame(width: 16)
        } trailing: {
            EmptyView()
        }
        .tag(ListID.project(p.id))
        .modifier(SidebarDrop(model: model, target: .project(p.id)))
    }

    private func areaRow(_ a: Area, _ folds: Bool?) -> some View {
        FoldingRow(title: a.title.isEmpty ? "New Area" : a.title, what: "Projects", selected: selection.wrappedValue == .area(a.id), weight: .bold,
                   folds: folds) { fold(.area(a.id), $0) } icon: {
            Image(systemName: areaSymbol(a.title))
                .font(.system(size: 13))
                .foregroundStyle(Palette.metaIcon)
                .frame(width: 16)
        } trailing: { EmptyView() }
        .tag(ListID.area(a.id))
        .modifier(SidebarDrop(model: model, target: .area(a.id)))
    }

    // MARK: Menus

    private func openInNewWindow(_ id: ListID) {
        openWindow(id: MainWindow.sceneID, value: id.storageKey)
    }

    @ViewBuilder private func menu(for id: ListID, _ outline: SidebarOutline) -> some View {
        Button("Open in New Window") { openInNewWindow(id) }
        if let space = outline.space(above: id) {
            Button(space.isThere ? "Remove Space Above" : "Add Space Above") {
                withAnimation(Motion.rows(reduce: reduceMotion)) { SidebarOrder.shared.apply(space: space.change, undo: undoManager) }
            }
        }
        switch id {
        case .project(let pid):
            if let p = library.snapshot.project(pid) {
                Divider()
                Button("Complete Project") { model.completeProject(p.id) }
                Menu("Move to Area") {
                    Button("No Area") { library.set(p.ref, ["area": nil], undo: undoManager, action: "Move Project") }
                    Divider()
                    ForEach(library.snapshot.areas) { a in
                        Button(a.title) { library.set(p.ref, ["area": .ref(a.id)], undo: undoManager, action: "Move Project") }
                    }
                }
                Button("History…") { model.showHistory(of: p.ref) }
                Divider()
                Button("Delete Project", role: .destructive) { model.askToDeleteList(p.ref) }
            }
        case .area(let aid):
            if let a = library.snapshot.area(aid) {
                Divider()
                let hides = folded.contains(id)
                Button(hides ? "Show Projects" : "Hide Projects") { fold(id, !hides) }
                Button("New Project in \(a.title)") {
                    if let id = library.addProject("New Project", area: a.id, undo: undoManager) {
                        model.go(to: .project(id))
                        model.renaming = RecordRef(.project, id)
                    }
                }
                Button("History…") { model.showHistory(of: a.ref) }
                Divider()
                Button("Delete Area", role: .destructive) { model.askToDeleteList(a.ref) }
            }
        case .notes:
            let hides = folded.contains(.notes)
            Divider()
            Button(hides ? "Show Folders" : "Hide Folders") { fold(.notes, !hides) }
            Button("New Folder") { model.newFolder() }
        case .folder(let fid):
            if let f = library.snapshot.folder(fid) {
                Divider()
                Button("Rename Folder") {
                    model.go(to: id)
                    model.renaming = f.ref
                }
                Button("History…") { model.showHistory(of: f.ref) }
                Divider()
                Button("Delete Folder", role: .destructive) { model.askToDeleteList(f.ref) }
            }
        default:
            EmptyView()
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            SyncStatusView()
            Spacer(minLength: 4)
            Menu {
                Button("New Project", systemImage: "circle") { model.newProject() }
                Button("New Area", systemImage: "square.stack") { model.newArea() }
                Button("New Folder", systemImage: "folder") { model.newFolder() }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New List")
            .accessibilityLabel("New List")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}

/// A sidebar item: the system draws the row and its selection; this lays out icon, title and counts.
private struct SidebarRow<Icon: View, Trailing: View>: View {
    let title: String
    let selected: Bool
    var weight: Font.Weight? = nil
    /// What clicking it does while it's selected.
    var clickedAgain: (() -> Void)?
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 8) {
                icon
                Text(title)
                    .fontWeight(weight)
                    .lineLimit(1)
                Spacer(minLength: 4)
            }
            .frame(maxHeight: .infinity)
            .background { if let clickedAgain { ClickAgain(isSelected: selected, action: clickedAgain) } }
            trailing
        }
    }
}

/// A row with others under it, with a chevron at its right that hides or shows them: there while the pointer is over the
/// row, and always while they're hidden.
private struct FoldingRow<Icon: View, Trailing: View>: View {
    let title: String
    /// "Projects", or "Folders" for All Notes.
    let what: String
    let selected: Bool
    var weight: Font.Weight?
    var foldsWhenClickedAgain = false
    /// Whether they're hidden. Nil when there are none.
    let folds: Bool?
    let fold: (Bool) -> Void
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    var body: some View {
        SidebarRow(title: title, selected: selected, weight: weight, clickedAgain: foldsWhenClickedAgain ? folds.map { hides in { fold(!hides) } } : nil) {
            icon
        } trailing: {
            if let folds {
                Button { fold(!folds) } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .rotationEffect(.degrees(folds ? 0 : 90))
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering || folds ? 1 : 0)
                .help(folds ? "Show \(what)" : "Hide \(what)")
                .accessibilityLabel("\(folds ? "Show" : "Hide") \(what) in \(title)")
            }
            trailing
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        // The chevron can't be reached while it's invisible.
        .accessibilityActions {
            if let folds { Button("\(folds ? "Show" : "Hide") \(what)") { fold(!folds) } }
        }
    }
}

/// Tells of a click on a row that's selected already, which a list says nothing about. It only watches: a gesture on the
/// row would get in the way of the list's own clicks and drags.
private struct ClickAgain: NSViewRepresentable {
    let isSelected: Bool
    let action: () -> Void

    func makeNSView(context: Context) -> Watcher { Watcher() }
    func updateNSView(_ view: Watcher, context: Context) { (view.isSelected, view.action) = (isSelected, action) }
    static func dismantleNSView(_ view: Watcher, coordinator: ()) { view.stop() }

    final class Watcher: NSView {
        var isSelected = false
        var action: () -> Void = {}
        private var monitor: Any?
        /// Whether the last click was on the row while it was selected.
        private var clicked = false
        /// Where the button went down, if the row was selected then.
        private var down: NSPoint?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) { [weak self] event in
                self?.watch(event)
                return event
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func watch(_ event: NSEvent) {
            let p = event.locationInWindow
            if event.type == .leftMouseDown {
                // Not a click that only brings the window forward, a menu's, or one for more than one row.
                let isMine = event.window === window && window?.isKeyWindow == true && event.modifierFlags.isDisjoint(with: [.command, .shift, .control])
                down = isMine && isSelected && isOver(p) ? p : nil
            } else if let from = down {
                down = nil
                let isClick = hypot(p.x - from.x, p.y - from.y) < 4
                // A double click opens a window instead, so its second click undoes what the first did, if that did anything.
                if isClick, event.clickCount == 1 || event.clickCount == 2 && clicked { action() }
                clicked = isClick && event.clickCount == 1
            } else { clicked = false }
        }

        /// And nothing's over the row, such as Quick Find.
        private func isOver(_ p: NSPoint) -> Bool {
            guard visibleRect.contains(convert(p, from: nil)), let frame = window?.contentView?.superview else { return false }
            var table: NSView? = superview
            while let t = table, !(t is NSTableView) { table = t.superview }
            guard let table, let hit = frame.hitTest(frame.convert(p, from: nil)) else { return false }
            return hit.isDescendant(of: table)
        }
    }
}

/// Lets a sidebar row take dragged to-dos and notes, with the row lit while one hovers.
private struct SidebarDrop: ViewModifier {
    let model: WindowModel
    let target: ListID
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: ListDrop.self) { items, _ in
                var todos: [UUID] = [], notes: [UUID] = []
                for item in items { switch item { case .todos(let ids): todos += ids; case .notes(let ids): notes += ids } }
                let tookTodos = !todos.isEmpty && model.drop(todos, onSidebar: target), tookNotes = !notes.isEmpty && model.dropNotes(notes, onSidebar: target)
                return tookTodos || tookNotes
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.22)) }
            }
    }
}

/// The sync line at the bottom of the sidebar: a 7pt dot and 11pt text, as in the mockups.
struct SyncStatusView: View {
    @Environment(AppModel.self) private var model: AppModel?
    @State private var showsRefused = false

    var body: some View {
        Group {
            if let model, model.connection != nil {
                if model.syncStatus.rejectedCount > 0 {
                    Button { showsRefused = true } label: {
                        SyncStatusLabel(status: model.syncStatus).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Show What Didn't Sync")
                    .popover(isPresented: $showsRefused, arrowEdge: .top) {
                        Form { RejectedChangesSection() }
                            .formStyle(.grouped)
                            .frame(width: 480)
                            .frame(minHeight: 160, maxHeight: 420)
                    }
                } else {
                    SyncStatusLabel(status: model.syncStatus)
                }
            } else {
                Label {
                    Text("Not connected")
                } icon: {
                    Circle().fill(.secondary).frame(width: 7, height: 7)
                }
            }
        }
        .labelStyle(SyncLabelStyle())
        .font(.system(size: 11))
        .foregroundStyle(Palette.muted)
        .lineLimit(1)
    }
}

private struct SyncLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon
            configuration.title
        }
    }
}
