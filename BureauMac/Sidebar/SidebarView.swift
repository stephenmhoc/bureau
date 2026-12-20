import BureauCore
import BureauKit
import SwiftUI

/// The sidebar: the built-in lists with their counts, then projects and areas, which take dropped to-dos and reorder
/// by drag. A New List button and the sync status sit at the bottom.
struct SidebarView: View {
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @State private var collapsed: Set<UUID> = []

    private var selection: Binding<ListID?> {
        Binding(get: { model.isSearching ? nil : model.list },
                set: { if let id = $0 { model.go(to: id) } })
    }

    var body: some View {
        let snapshot = library.snapshot
        let looseProjects = snapshot.projects.filter { $0.area == nil && $0.isOpen }
        List(selection: selection) {
            Section {
                ForEach([ListID.inbox], id: \.self) { row($0) }
            }
            Section {
                ForEach([ListID.today, .upcoming, .anytime, .someday], id: \.self) { row($0) }
            }
            Section {
                ForEach([ListID.logbook, .trash], id: \.self) { row($0) }
            }
            if !looseProjects.isEmpty {
                Section {
                    ForEach(looseProjects) { projectRow($0) }
                        .onMove { from, to in reorder(looseProjects, from: from, to: to) }
                }
            }
            Section {
                ForEach(snapshot.areas) { area in
                    let projects = snapshot.projects.filter { $0.area == area.id && $0.isOpen }
                    DisclosureGroup(isExpanded: expansion(area.id)) {
                        ForEach(projects) { projectRow($0) }
                            .onMove { from, to in reorder(projects, from: from, to: to) }
                    } label: {
                        areaRow(area)
                    }
                }
                .onMove { from, to in reorder(snapshot.areas, from: from, to: to) }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    // MARK: Rows

    private func row(_ id: ListID) -> some View {
        SidebarRow(id: id, title: id.title(in: library.snapshot)) {
            Image(systemName: id.symbol).foregroundStyle(id.tint)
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
            if n > 0 { Text("\(n)").foregroundStyle(.secondary).monospacedDigit() }
        case .today:
            let n = library.badge(.today)
            let due = library.list(.today).allTodos.filter { $0.isOpen && ($0.deadline.map { $0 <= library.today } ?? false) }.count
            HStack(spacing: 6) {
                if due > 0 {
                    Text("\(due)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.red))
                        .help("\(due) deadline\(due == 1 ? "" : "s") due")
                }
                if n > 0 { Text("\(n)").foregroundStyle(.secondary).monospacedDigit() }
            }
        default:
            EmptyView()
        }
    }

    private func projectRow(_ p: Project) -> some View {
        let progress = library.progress(of: p.id)
        return SidebarRow(id: .project(p.id), title: p.title.isEmpty ? "New Project" : p.title) {
            ProgressPie(done: progress.done, total: progress.total)
                .frame(width: 14, height: 14)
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
        SidebarRow(id: .area(a.id), title: a.title.isEmpty ? "New Area" : a.title) {
            Image(systemName: ListID.area(a.id).symbol).foregroundStyle(.secondary)
        } trailing: {
            EmptyView()
        }
        .fontWeight(.semibold)
        .tag(ListID.area(a.id))
        .modifier(SidebarDrop(model: model, target: .area(a.id)))
        .contextMenu {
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
            Menu {
                Button("New Project", systemImage: "circle") { model.newProject() }
                Button("New Area", systemImage: "cube") { model.newArea() }
            } label: {
                Label("New List", systemImage: "plus")
            }
            .menuStyle(.button)
            .buttonStyle(.borderless)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New Project or Area")
            Spacer(minLength: 4)
            SyncStatusView()
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: Helpers

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(get: { !collapsed.contains(id) },
                set: { open in if open { collapsed.remove(id) } else { collapsed.insert(id) } })
    }

    private func reorder<T: SidebarOrdered>(_ items: [T], from: IndexSet, to destination: Int) {
        guard let i = from.first else { return }
        let moving = items[i]
        let after = destination > 0 ? items[destination - 1] : nil
        let before = destination < items.count ? items[destination] : nil
        guard after?.id != moving.id, before?.id != moving.id else { return }
        library.reorderRecord(moving.ref, after: after?.sortKey, before: before?.sortKey, undo: undoManager)
    }
}

protocol SidebarOrdered: Identifiable where ID == UUID {
    var ref: RecordRef { get }
    var sortKey: String { get }
}

extension Project: SidebarOrdered {}
extension Area: SidebarOrdered {}

private struct SidebarRow<Icon: View, Trailing: View>: View {
    let id: ListID
    let title: String
    @ViewBuilder let icon: Icon
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Label { Text(title).lineLimit(1) } icon: { icon }
            Spacer(minLength: 4)
            trailing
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
            .listRowBackground(targeted ? RoundedRectangle(cornerRadius: 6).fill(Color.accentColor.opacity(0.25)).padding(.horizontal, 10) : nil)
    }
}

/// A project's progress, as Things draws it: a ring with a filling wedge.
struct ProgressPie: View {
    let done: Int
    let total: Int
    var tint: Color = .blue

    var body: some View {
        let fraction = total == 0 ? 0 : Double(done) / Double(total)
        ZStack {
            Circle().strokeBorder(tint, lineWidth: 1.5)
            PieWedge(fraction: fraction)
                .fill(tint)
                .padding(3)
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

/// The sync line at the bottom of the sidebar. A placeholder until the app model provides the real status.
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
                    Circle().fill(.secondary).frame(width: 6, height: 6)
                }
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }
}
