import BureauCore
import BureauKit
import SwiftUI

/// The sidebar: the system's, laid out by area: Inbox, Today and Upcoming, then each area in bold with its to-dos, notes and
/// blog and then its projects lined up under it, folders under the notes they're for, and at the foot what belongs to no area: Agent Notes, Logbook and Trash.
/// What's under an area is hidden and shown by the chevron at its right. Rows take dropped to-dos and notes, and all but an
/// area's own lists can be dragged to another place, which only this Mac remembers; a project or folder dragged under another area
/// moves there, and a folder's place is the same on every device. The sync status and a New List button sit at the bottom.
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
        let outline = SidebarOutline(s, arrangement: SidebarOrder.shared.arrangement, collapsed: folded, inbox: library.hasInbox, trash: true)
        List(selection: selection) {
            ForEach(outline.rows, id: \.self) { r in
                if case .list(let id, _) = r {
                    row(id, in: s, folds: outline.hasFolded(id)).padding(.leading, CGFloat(outline.depth(of: id)) * 14).moveDisabled(!outline.canMove(id))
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
        // The arrows hide and show what's under the selected area, as in any outline.
        .onKeyPress(.leftArrow) { foldSelected(true, outline) }
        .onKeyPress(.rightArrow) { foldSelected(false, outline) }
        // As in Things, double-clicking a list opens it in a window of its own.
        .contextMenu(forSelectionType: ListID.self) { ids in
            if let id = ids.first { menu(for: id) }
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
        case .folder(let f): if let f = s.folder(f) { folderRow(f, folds) }
        default: row(id, folds)
        }
    }

    // MARK: Rows

    private func row(_ id: ListID, _ folds: Bool?) -> some View {
        FoldingRow(title: id.partTitle ?? id.title(in: library.snapshot), spoken: id.title(in: library.snapshot), what: "Folders", folds: folds) { fold(id, $0) } icon: { icon(id) } trailing: { counts(id) }
            .tag(id)
            .modifier(SidebarDrop(model: model, target: id))
    }

    private func icon(_ id: ListID) -> some View {
        Image(systemName: id.symbol)
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(id.tint)
            .frame(width: 16)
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
        default:
            EmptyView()
        }
    }

    private func count(_ n: Int) -> some View {
        Text("\(n)").font(.system(size: 12)).foregroundStyle(Palette.muted).monospacedDigit()
    }

    private func projectRow(_ p: Project) -> some View {
        let progress = library.progress(of: p.id)
        return SidebarRow(title: p.title.isEmpty ? "New Project" : p.title) {
            ProgressPie(done: progress.done, total: progress.total, lineWidth: 1.6)
                .frame(width: 13, height: 13)
                .frame(width: 16)
        } trailing: {
            EmptyView()
        }
        .tag(ListID.project(p.id))
        .modifier(SidebarDrop(model: model, target: .project(p.id)))
    }

    private func folderRow(_ f: Folder, _ folds: Bool?) -> some View {
        let id = ListID.folder(f.id)
        return FoldingRow(title: f.name, what: "Folders", folds: folds) { fold(id, $0) } icon: { icon(id) } trailing: { EmptyView() }
            .tag(id)
            .modifier(SidebarDrop(model: model, target: id))
    }

    private func areaRow(_ a: Area, _ folds: Bool?) -> some View {
        FoldingRow(title: a.title.isEmpty ? "New Area" : a.title, weight: .bold, folds: folds) { fold(.area(a.id), $0) } icon: {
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
        openWindow(id: MainWindow.sceneID, value: id.token)
    }

    @ViewBuilder private func menu(for id: ListID) -> some View {
        Button("Open in New Window") { openInNewWindow(id) }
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
                Button("New Folder in \(p.title.isEmpty ? "New Project" : p.title)") { model.newFolder(in: NotePlace(project: p.id)) }
                Button("History…") { model.showHistory(of: p.ref) }
                Divider()
                Button("Delete Project", role: .destructive) { model.askToDeleteList(p.ref) }
            }
        case .area(let aid):
            if let a = library.snapshot.area(aid) {
                Divider()
                let hides = folded.contains(id)
                Button(hides ? "Show Lists" : "Hide Lists") { fold(id, !hides) }
                Button("New Project in \(a.title)") {
                    model.newProject(in: a.id)
                }
                Button("New Folder in \(a.title)") { model.newFolder(in: NotePlace(area: a.id)) }
                AreaBlogMenu(area: a, undo: undoManager)
                Button("History…") { model.showHistory(of: a.ref) }
                Divider()
                Button("Delete Area", role: .destructive) { model.askToDeleteList(a.ref) }
            }
        case .areaNotes(let aid):
            Divider()
            Button("New Folder") { model.newFolder(in: NotePlace(area: aid)) }
        case .folder(let fid):
            if let f = library.snapshot.folder(fid) {
                Divider()
                model.menu(for: f, undo: undoManager)
            }
        case .areaBlog(let aid):
            if let a = library.snapshot.area(aid) {
                Divider()
                AreaBlogMenu(area: a, undo: undoManager)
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
                let areas = library.snapshot.areas
                if areas.count < 2 {
                    Button("New Project", systemImage: "circle") { model.newProject() }
                } else {
                    ForEach(areas) { a in Button("New Project in \(a.title.isEmpty ? "New Area" : a.title)", systemImage: "circle") { model.newProject(in: a.id) } }
                    Divider()
                }
                Button("New Folder", systemImage: "folder.badge.plus") { model.newFolder() }
                Button("New Area", systemImage: "square.stack") { model.newArea() }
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
    /// Read out in place of the title, where that leaves out whose it is.
    var spoken: String?
    var weight: Font.Weight? = nil
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            icon
            Text(title)
                .fontWeight(weight)
                .lineLimit(1)
                .accessibilityLabel(spoken ?? title)
            Spacer(minLength: 4)
            trailing
        }
    }
}

/// A row with others under it, with a chevron at its right that hides or shows them: there while the pointer is over the
/// row, and always while they're hidden.
private struct FoldingRow<Icon: View, Trailing: View>: View {
    let title: String
    var spoken: String?
    var weight: Font.Weight?
    /// What they are.
    var what = "Lists"
    /// Whether they're hidden. Nil when there are none.
    let folds: Bool?
    let fold: (Bool) -> Void
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing
    @State private var hovering = false

    var body: some View {
        SidebarRow(title: title, spoken: spoken, weight: weight) {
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
                .help("\(folds ? "Show" : "Hide") \(what)")
                .accessibilityLabel("\(folds ? "Show" : "Hide") \(what) in \(spoken ?? title)")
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

/// Lets a sidebar row, or a folder's in a list, take dragged to-dos and notes, with the row lit while one hovers.
struct SidebarDrop: ViewModifier {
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
