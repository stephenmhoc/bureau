import BureauCore
import BureauKit
import SwiftUI

/// The sidebar, as in the mockups: a floating glass panel with the built-in lists and their counts, then Areas with
/// their projects. Rows take dropped to-dos; areas and projects reorder by drag, and a project dragged under another
/// area moves there. The sync status and a New List button sit at the bottom.
struct SidebarView: View {
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @State private var collapsed: Set<UUID> = []

    private var selection: Binding<ListID?> {
        Binding(get: { model.isSearching ? nil : model.list },
                set: { if let id = $0 { model.go(to: id) } })
    }

    /// Areas and projects in sidebar order, flattened so one drag can move a project into another area.
    private enum Item: Identifiable, Hashable {
        case area(Area), project(Project)
        var id: UUID { switch self { case .area(let a): a.id; case .project(let p): p.id } }
    }

    private var items: [Item] {
        let s = library.snapshot
        var out = s.projects.filter { $0.area == nil && $0.isOpen }.map(Item.project)
        for a in s.areas {
            out.append(.area(a))
            if !collapsed.contains(a.id) { out += s.projects.filter { $0.area == a.id && $0.isOpen }.map(Item.project) }
        }
        return out
    }

    var body: some View {
        let items = items
        VStack(spacing: 0) {
            List(selection: selection) {
                Color.clear.frame(height: 14).sidebarRow().selectionDisabled()
                ForEach([ListID.inbox, .today, .upcoming, .anytime, .someday, .logbook], id: \.self) { id in
                    row(id)
                        .background { if id == .inbox { TableHighlightOff() } }
                }
                if !library.snapshot.areas.isEmpty {
                    Text("Areas")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 12).padding(.bottom, 3).padding(.leading, 8)
                        .sidebarRow()
                        .selectionDisabled()
                } else if !items.isEmpty {
                    Color.clear.frame(height: 12).sidebarRow().selectionDisabled()
                }
                ForEach(items) { item in
                    switch item {
                    case .area(let a): areaRow(a)
                    case .project(let p): projectRow(p)
                    }
                }
                .onMove { from, to in move(items, from: from, to: to) }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            footer
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 24)
        .background {
            // Thick glass, floating 8pt in from the window's edges, as in the mockups. (macOS 27's own sidebar
            // runs edge to edge.)
            Color.clear
                .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(8)
                .ignoresSafeArea()
        }
        .containerBackground(.clear, for: .window)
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
        return SidebarRow(title: p.title.isEmpty ? "New Project" : p.title, selected: selection.wrappedValue == .project(p.id),
                          height: 28, leading: p.area == nil ? 8 : 30, color: Palette.projectText) {
            ProgressPie(done: progress.done, total: progress.total, lineWidth: 1.6)
                .frame(width: 13, height: 13)
        } trailing: {
            EmptyView()
        }
        // Someday projects are dimmed, as in Things.
        .opacity(p.isSomeday ? 0.5 : 1)
        .tag(ListID.project(p.id))
        .modifier(SidebarDrop(model: model, target: .project(p.id)))
        .contextMenu {
            Button("Complete Project") { model.completeProject(p.id) }
            Menu("Move to Area") {
                Button("No Area") { library.set(p.ref, ["area": nil], undo: undoManager, action: "Move Project") }
                Divider()
                ForEach(library.snapshot.areas) { a in
                    Button(a.title) { library.set(p.ref, ["area": .ref(a.id)], undo: undoManager, action: "Move Project") }
                }
            }
            Divider()
            Button("Delete Project", role: .destructive) { model.deleteList(p.ref) }
        }
    }

    private func areaRow(_ a: Area) -> some View {
        SidebarRow(title: a.title.isEmpty ? "New Area" : a.title, selected: selection.wrappedValue == .area(a.id)) {
            Image(systemName: areaSymbol(a.title))
                .font(.system(size: 13))
                .foregroundStyle(Palette.metaIcon)
                .frame(width: 16)
        } trailing: {
            if collapsed.contains(a.id) {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.muted)
            }
        }
        .tag(ListID.area(a.id))
        .modifier(SidebarDrop(model: model, target: .area(a.id)))
        .contextMenu {
            Button(collapsed.contains(a.id) ? "Show Projects" : "Hide Projects") {
                if collapsed.contains(a.id) { collapsed.remove(a.id) } else { collapsed.insert(a.id) }
            }
            Button("New Project in \(a.title)") {
                if let id = library.addProject("New Project", area: a.id, undo: undoManager) {
                    model.go(to: .project(id))
                    model.renaming = RecordRef(.project, id)
                }
            }
            Divider()
            Button("Delete Area", role: .destructive) { model.deleteList(a.ref) }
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
        .padding(.horizontal, 8)
        .padding(.top, 6)
    }

    // MARK: Reordering

    /// A drag in the areas and projects: an area moves among areas; a project moves among the projects of the area
    /// it lands under, changing area if need be.
    private func move(_ items: [Item], from: IndexSet, to destination: Int) {
        guard let i = from.first else { return }
        let before = items[..<destination].enumerated().filter { $0.offset != i }.map(\.element)
        let after = items[destination...].enumerated().filter { $0.offset + destination != i }.map(\.element)
        switch items[i] {
        case .area(let a):
            let prev = before.reversed().compactMap { if case .area(let x) = $0 { x } else { nil } }.first
            let next = after.compactMap { if case .area(let x) = $0 { x } else { nil } }.first
            library.reorderRecord(a.ref, after: prev?.sortKey, before: next?.sortKey, undo: undoManager)
        case .project(let p):
            // The area it lands under is the nearest area row above.
            let area: UUID? = before.reversed().compactMap { if case .area(let x) = $0 { x.id } else { nil } }.first
            let prev: Project? = { if case .project(let x)? = before.last, x.area == area { x } else { nil } }()
            let next: Project? = { if case .project(let x)? = after.first, x.area == area { x } else { nil } }()
            undoManager?.beginUndoGrouping()
            if p.area != area { library.set(p.ref, ["area": area.map { .ref($0) } ?? nil], undo: undoManager) }
            library.reorderRecord(p.ref, after: prev?.sortKey, before: next?.sortKey, undo: undoManager)
            undoManager?.endUndoGrouping()
            undoManager?.setActionName("Move Project")
        }
    }
}

private extension View {
    /// A sidebar list row: no insets, separator or background, so the row draws itself as in the mockups.
    func sidebarRow() -> some View {
        listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// A sidebar item (.side a): 13pt, 31pt high, an 8pt-rounded highlight when selected.
private struct SidebarRow<Icon: View, Trailing: View>: View {
    let title: String
    let selected: Bool
    var height: CGFloat = 31
    var leading: CGFloat = 8
    var color: Color = Palette.ink
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            icon
            Text(title)
                .font(.system(size: 13, weight: selected ? .semibold : .regular))
                .foregroundStyle(color)
                .lineLimit(1)
            Spacer(minLength: 4)
            trailing
        }
        .padding(.leading, leading)
        .padding(.trailing, 8)
        .frame(height: height)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(selected ? Palette.sidebarSelection : .clear))
        .contentShape(Rectangle())
        .sidebarRow()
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
