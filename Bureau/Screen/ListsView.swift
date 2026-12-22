import BureauCore
import BureauKit
import SwiftUI

/// The lists: the iPad's sidebar and the iPhone's first screen. Laid out as on the Mac, in one flat run of rows, so
/// projects line up with their area.
struct ListsView: View {
    @Bindable var model: ScreenModel
    /// Whether this is a screen of its own, on an iPhone or in a small window, and not a sidebar. (A sidebar's own
    /// size class is always compact, so it can't tell.)
    let fillsWindow: Bool
    @Environment(AppModel.self) private var app
    @SceneStorage("collapsedAreas") private var collapsedAreas = ""
    @State private var showsSettings = false

    private var library: Library { model.library }
    private var collapsed: Set<UUID> { Set(collapsedAreas.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }

    var body: some View {
        let s = library.snapshot
        let outline = SidebarOutline(projects: s.projects.filter(\.isOpen), areas: s.areas, collapsed: collapsed)
        List(selection: $model.shown) {
            Section { row(.inbox) }
            Section { ForEach([ListID.today, .upcoming, .anytime, .someday], id: \.self, content: row) }
            Section { ForEach([ListID.logbook, .trash], id: \.self, content: row) }
            Section {
                ForEach(outline.rows, id: \.self) { outlineRow($0, in: s) }
                    .onMove { from, to in
                        if let i = from.first, let move = outline.move(from: i, to: to) { apply(move) }
                    }
            }
        }
        .listStyle(.sidebar)
        .listSectionSpacing(fillsWindow ? 14 : 10)
        .environment(\.defaultMinListRowHeight, 10)
        .safeAreaInset(edge: .bottom) { if fillsWindow { Color.clear.frame(height: 70) } }
        .overlay(alignment: .bottom) { if fillsWindow { buttons } }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("New Project", systemImage: "circle") { newProject() }
                    Button("New Area", systemImage: "square.stack") { newArea() }
                    Divider()
                    Button("Settings", systemImage: "gear") { showsSettings = true }
                } label: { Label("More", systemImage: "ellipsis") }
            }
        }
        .sheet(isPresented: $showsSettings) { SettingsView() }
    }

    private var buttons: some View {
        HStack {
            Button { model.isSearching = true } label: {
                Image(systemName: "magnifyingglass").font(.title2).frame(width: 60, height: 60)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .accessibilityLabel("Search")
            Spacer()
            AddButton(model: model)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 6)
    }

    // MARK: Rows

    private func row(_ id: ListID) -> some View {
        ListsRow(title: id.title(in: library.snapshot), symbol: id == .today ? "star.fill" : id.symbol, tint: id.tint) {
            let n = id == .inbox || id == .today ? library.badge(id) : 0
            let due = id == .today ? library.list(.today).allTodos.count { t in t.isOpen && (t.deadline.map { $0 <= library.today } ?? false) } : 0
            if due > 0 {
                Text("\(due)").font(.footnote.weight(.semibold)).foregroundStyle(.white)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .background(Capsule().fill(Palette.due))
                    .accessibilityLabel("\(due) due")
            }
            if n > 0 { Text("\(n)").foregroundStyle(.secondary).monospacedDigit() }
        }
        .modifier(ListsRowBehaviour(model: model, list: id))
    }

    @ViewBuilder private func outlineRow(_ row: SidebarOutline.Row, in s: LibrarySnapshot) -> some View {
        switch row {
        case .project(let id, _):
            if let p = s.project(id) {
                let progress = library.progress(of: id)
                Label {
                    Text(p.title.isEmpty ? "New Project" : p.title).foregroundStyle(Palette.projectText)
                } icon: {
                    ProgressPie(done: progress.done, total: progress.total, lineWidth: 1.8).frame(width: 19, height: 19)
                }
                .opacity(p.isSomeday ? 0.5 : 1)
                .modifier(ListsRowBehaviour(model: model, list: .project(id)))
            }
        case .area(let id):
            if let a = s.area(id) {
                let hidden = collapsed.contains(id)
                ListsRow(title: a.title.isEmpty ? "New Area" : a.title, symbol: areaSymbol(a.title), tint: Palette.metaIcon, bold: true) {
                    if s.projects.contains(where: { $0.area == id && $0.isOpen }) {
                        Button { toggle(id) } label: {
                            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                                .rotationEffect(.degrees(hidden ? 0 : 90))
                                .frame(width: 44, height: 30).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(hidden ? "Show Projects" : "Hide Projects")
                    }
                }
                .modifier(ListsRowBehaviour(model: model, list: .area(id)))
            }
        case .gap:
            Color.clear.frame(height: 10).listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                .moveDisabled(true).selectionDisabled().accessibilityHidden(true)
        }
    }

    // MARK: Changes

    private func toggle(_ area: UUID) {
        withAnimation {
            collapsedAreas = collapsed.symmetricDifference([area]).intersection(library.snapshot.areas.map(\.id))
                .map(\.uuidString).sorted().joined(separator: ",")
        }
    }

    private func newProject() {
        let area: UUID? = switch model.shown {
        case .area(let a): a
        case .project(let p): library.snapshot.project(p)?.area
        default: nil
        }
        guard let id = library.addProject("", area: area, undo: model.undo) else { return }
        model.go(to: .project(id))
        model.renaming = RecordRef(.project, id)
    }

    private func newArea() {
        guard let id = library.addArea("", undo: model.undo) else { return }
        model.go(to: .area(id))
        model.renaming = RecordRef(.area, id)
    }

    private func apply(_ move: SidebarOutline.Move) {
        library.apply(move, undo: model.undo)
    }
}

/// An icon, a title and what's at the row's end.
private struct ListsRow<Trailing: View>: View {
    let title: String
    let symbol: String
    let tint: Color
    var bold = false
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(spacing: 8) {
            Label { Text(title).fontWeight(bold ? .bold : .regular) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
            Spacer(minLength: 4)
            trailing
        }
    }
}

/// Selecting a list, dropping to-dos on it, and opening it in a window of its own on the iPad.
private struct ListsRowBehaviour: ViewModifier {
    let model: ScreenModel
    let list: ListID
    @State private var targeted = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    func body(content: Content) -> some View {
        content
            .tag(list)
            .listRowSeparator(.hidden)
            .listRowBackground(targeted ? RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.accentColor.opacity(0.3)) : nil)
            .dropDestination(for: TodoDrag.self) { items, _ in
                model.drop(items.flatMap(\.ids), onto: list)
            } isTargeted: { targeted = $0 }
            .contextMenu {
                if supportsMultipleWindows {
                    Button("Open in New Window", systemImage: "macwindow.badge.plus") { openWindow(value: list) }
                }
            }
    }
}
