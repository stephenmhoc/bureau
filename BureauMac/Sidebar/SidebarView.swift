import BureauCore
import BureauKit
import SwiftUI

/// The sidebar: the system's, laid out as Things': Inbox, then Today to Someday, then Logbook and Trash, then projects
/// with no area, then each area in bold with its projects lined up under it, collapsing under its disclosure triangle. Rows take dropped to-dos; areas and projects reorder by drag, and a
/// project dragged into another area moves there. The sync status and a New List button sit at the bottom.
struct SidebarView: View {
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    /// The areas whose projects are hidden, kept per window across launches.
    @SceneStorage("sidebar.collapsedAreas") private var collapsedAreas = ""

    private var selection: Binding<ListID?> {
        Binding(get: { model.isSearching ? nil : model.list },
                set: { if let id = $0 { model.go(to: id) } })
    }

    private var collapsed: Set<UUID> { Set(collapsedAreas.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }

    private func expanded(_ area: UUID) -> Binding<Bool> {
        Binding(get: { !collapsed.contains(area) },
                set: { open in
                    var c = collapsed
                    if open { c.remove(area) } else { c.insert(area) }
                    // Forget areas that no longer exist.
                    let areas = Set(library.snapshot.areas.map(\.id))
                    collapsedAreas = c.filter(areas.contains).map(\.uuidString).sorted().joined(separator: ",")
                })
    }

    var body: some View {
        let s = library.snapshot
        let loose = s.projects.filter { $0.area == nil && $0.isOpen }
        List(selection: selection) {
            Section { row(.inbox).background(FlatOutline()) }
            Section { ForEach([ListID.today, .upcoming, .anytime, .someday], id: \.self) { id in row(id) } }
            Section { ForEach([ListID.logbook, .trash], id: \.self) { id in row(id) } }
            Section {
                ForEach(loose) { p in projectRow(p) }
                    .onMove { from, to in moveProjects(loose, from: from, to: to, area: nil) }
                    .onInsert(of: [.plainText]) { _, providers in insertProjects(providers, area: nil) }
                ForEach(s.areas) { a in
                    let mine = s.projects.filter { $0.area == a.id && $0.isOpen }
                    DisclosureGroup(isExpanded: expanded(a.id)) {
                        ForEach(mine) { p in projectRow(p) }
                            .onMove { from, to in moveProjects(mine, from: from, to: to, area: a.id) }
                            .onInsert(of: [.plainText]) { _, providers in insertProjects(providers, area: a.id) }
                        // Space before the next area. The system makes it a full row high; a section per area would be
                        // tighter, but areas couldn't be dragged into order.
                        Color.clear.frame(height: 1).selectionDisabled().accessibilityHidden(true)
                    } label: {
                        areaRow(a)
                    }
                }
                .onMove { from, to in moveAreas(s.areas, from: from, to: to) }
            }
        }
        .listStyle(.sidebar)
        // As in Things, double-clicking a list opens it in a window of its own.
        .contextMenu(forSelectionType: ListID.self) { ids in
            if let id = ids.first { menu(for: id) }
        } primaryAction: { ids in
            for id in ids { openInNewWindow(id) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    // MARK: Rows

    private func row(_ id: ListID) -> some View {
        SidebarRow(title: id.title(in: library.snapshot), selected: selection.wrappedValue == id) {
            Image(systemName: id.symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(id.tint)
                .frame(width: 16)
        } trailing: {
            counts(id)
        }
        .tag(id)
        .modifier(SidebarDrop(model: model, target: id))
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
        return SidebarRow(title: p.title.isEmpty ? "New Project" : p.title, selected: selection.wrappedValue == .project(p.id)) {
            ProgressPie(done: progress.done, total: progress.total, lineWidth: 1.6)
                .frame(width: 13, height: 13)
                .frame(width: 16)
        } trailing: {
            EmptyView()
        }
        // `List` pads a disclosure group's rows by this much, besides the outline's own indent (`FlatOutline`).
        .padding(.leading, p.area == nil ? 0 : -12)
        // Someday projects are dimmed, as in Things.
        .opacity(p.isSomeday ? 0.5 : 1)
        .tag(ListID.project(p.id))
        // Dragged into another area's projects, it moves there.
        .itemProvider { NSItemProvider(object: (Self.projectDragPrefix + p.id.uuidString) as NSString) }
        .modifier(SidebarDrop(model: model, target: .project(p.id)))
    }

    private func areaRow(_ a: Area) -> some View {
        SidebarRow(title: a.title.isEmpty ? "New Area" : a.title, selected: selection.wrappedValue == .area(a.id), weight: .bold) {
            Image(systemName: areaSymbol(a.title))
                .font(.system(size: 13))
                .foregroundStyle(Palette.metaIcon)
                .frame(width: 16)
        } trailing: {
            EmptyView()
        }
        .tag(ListID.area(a.id))
        .modifier(SidebarDrop(model: model, target: .area(a.id)))
    }

    // MARK: Menus

    private func openInNewWindow(_ id: ListID) {
        openWindow(id: MainWindow.sceneID, value: id.storageKey)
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
                Button("History…") { model.showHistory(of: p.ref) }
                Divider()
                Button("Delete Project", role: .destructive) { model.deleteList(p.ref) }
            }
        case .area(let aid):
            if let a = library.snapshot.area(aid) {
                Divider()
                Button(collapsed.contains(a.id) ? "Show Projects" : "Hide Projects") {
                    expanded(a.id).wrappedValue = collapsed.contains(a.id)
                }
                Button("New Project in \(a.title)") {
                    if let id = library.addProject("New Project", area: a.id, undo: undoManager) {
                        model.go(to: .project(id))
                        model.renaming = RecordRef(.project, id)
                    }
                }
                Button("History…") { model.showHistory(of: a.ref) }
                Divider()
                Button("Delete Area", role: .destructive) { model.deleteList(a.ref) }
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

    // MARK: Reordering

    nonisolated static let projectDragPrefix = "bureau-project:"

    private func moveAreas(_ areas: [Area], from: IndexSet, to destination: Int) {
        guard let i = from.first else { return }
        let others = areas.enumerated().filter { $0.offset != i }.map(\.element)
        let slot = areas[..<destination].enumerated().filter { $0.offset != i }.count
        let prev = slot > 0 ? others[slot - 1] : nil
        let next = slot < others.count ? others[slot] : nil
        library.reorderRecord(areas[i].ref, after: prev?.sortKey, before: next?.sortKey, undo: undoManager)
    }

    /// A drag among one area's projects (or the projects with no area).
    private func moveProjects(_ projects: [Project], from: IndexSet, to destination: Int, area: UUID?) {
        guard let i = from.first else { return }
        let others = projects.enumerated().filter { $0.offset != i }.map(\.element)
        let slot = projects[..<destination].enumerated().filter { $0.offset != i }.count
        place(projects[i], at: slot, among: others, area: area)
    }

    /// Projects dragged in from another area: they join this one, at the end.
    private func insertProjects(_ providers: [NSItemProvider], area: UUID?) {
        for provider in providers {
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let text = object as? String, text.hasPrefix(Self.projectDragPrefix),
                      let id = UUID(uuidString: String(text.dropFirst(Self.projectDragPrefix.count))) else { return }
                Task { @MainActor in
                    let s = library.snapshot
                    guard let p = s.project(id), p.area != area else { return }
                    let others = s.projects.filter { $0.area == area && $0.isOpen && $0.id != id }
                    place(p, at: others.count, among: others, area: area)
                }
            }
        }
    }

    private func place(_ p: Project, at slot: Int, among others: [Project], area: UUID?) {
        let prev = slot > 0 ? others[slot - 1] : nil
        let next = slot < others.count ? others[slot] : nil
        undoManager?.beginUndoGrouping()
        if p.area != area { library.set(p.ref, ["area": area.map { .ref($0) } ?? nil], undo: undoManager) }
        library.reorderRecord(p.ref, after: prev?.sortKey, before: next?.sortKey, undo: undoManager)
        undoManager?.endUndoGrouping()
        undoManager?.setActionName("Move Project")
    }
}

/// A sidebar item: the system draws the row and its selection; this lays out icon, title and counts.
private struct SidebarRow<Icon: View, Trailing: View>: View {
    let title: String
    let selected: Bool
    var weight: Font.Weight? = nil
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            icon
            Text(title)
                .fontWeight(weight)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing
        }
    }
}

/// Lines an area's projects up with the area, as Things does, by turning off the indent of the outline under the
/// sidebar's `List`. Place it in one row's background.
private struct FlatOutline: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? Probe)?.flatten() }

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            flatten()
        }

        func flatten() {
            DispatchQueue.main.async { [weak self] in
                var view = self?.superview
                while let v = view {
                    if let outline = v as? NSOutlineView {
                        if outline.indentationPerLevel != 0 { outline.indentationPerLevel = 0 }
                        return
                    }
                    view = v.superview
                }
            }
        }
    }
}

/// Lets a sidebar row take dragged to-dos, with the row lit while one hovers.
private struct SidebarDrop: ViewModifier {
    let model: WindowModel
    let target: ListID
    @State private var targeted = false

    func body(content: Content) -> some View {
        content
            .dropDestination(for: TodoDrag.self) { items, _ in
                model.drop(items.flatMap(\.ids), onSidebar: target)
            } isTargeted: { targeted = $0 }
            .overlay {
                if targeted { RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.22)) }
            }
    }
}

/// A project's progress, as Things draws it: a ring with a filling wedge.
struct ProgressPie: View {
    let done: Int
    let total: Int
    var tint: Color = Palette.blue
    var lineWidth: CGFloat = 1.5

    var body: some View {
        let fraction = total == 0 ? 0 : Double(done) / Double(total)
        ZStack {
            Circle().strokeBorder(tint, lineWidth: lineWidth)
            PieWedge(fraction: fraction)
                .fill(tint)
                .padding(lineWidth * 2)
        }
        .accessibilityLabel("\(done) of \(total) done")
    }
}

private nonisolated struct PieWedge: Shape {
    var fraction: Double

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard fraction > 0 else { return p }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        p.move(to: c)
        p.addArc(center: c, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90),
                 endAngle: .degrees(-90 + 360 * min(fraction, 1)), clockwise: false)
        p.closeSubpath()
        return p
    }
}

/// The sync line at the bottom of the sidebar: a 7pt dot and 11pt text, as in the mockups.
struct SyncStatusView: View {
    @Environment(AppModel.self) private var model: AppModel?

    var body: some View {
        Group {
            if let model, model.connection != nil {
                SyncStatusLabel(status: model.syncStatus)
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
