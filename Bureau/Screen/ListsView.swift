import BureauCore
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// The lists (.side and .home): the iPad's sidebar and the iPhone's first screen. One flat run of rows, so projects
/// line up with their area.
struct ListsView: View {
    @Bindable var model: ScreenModel
    /// Whether this is a screen of its own, on an iPhone or in a small window, and not a sidebar.
    let fillsWindow: Bool
    @SceneStorage("collapsedAreas") private var collapsedAreas = ""
    @State private var showsSettings = false
    @State private var bottomGap: CGFloat = 0
    @State private var drop = ListDrop()
    /// The project or area whose deletion is being confirmed.
    @State private var deleting: RecordRef?
    @Namespace private var zoom
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var library: Library { model.library }
    private var collapsed: Set<UUID> { Set(collapsedAreas.split(separator: ",").compactMap { UUID(uuidString: String($0)) }) }

    var body: some View {
        let s = library.snapshot
        let outline = SidebarOutline(projects: s.projects.filter(\.isOpen), areas: s.areas, collapsed: collapsed)
        // A stack rather than a `List`, whose rows turn down to-dos being moved onto them.
        ScrollView {
            VStack(spacing: 0) {
                ForEach([ListID.inbox, .today, .upcoming, .anytime, .someday, .logbook], id: \.self) { id in
                    row(id).padding(.top, id == .today || id == .logbook ? 12 : 0)
                }
                ForEach(ListID.noteLists(in: s), id: \.self) { id in
                    noteRow(id, in: s).padding(.top, id == .notes ? 12 : 0)
                }
                Color.clear.frame(height: 12)
                ForEach(outline.rows, id: \.self) { r in
                    if case .gap = r { outlineRow(r, in: s) } else {
                        outlineRow(r, in: s)
                            .onDrag {
                                drop.moving = r
                                let provider = NSItemProvider()
                                provider.registerDataRepresentation(for: .bureauListRow, visibility: .ownProcess) { [window = drop.window] done in
                                    done(window, nil)
                                    return nil
                                }
                                return provider
                            }
                    }
                }
            }
            .animation(Motion.rows(reduce: reduceMotion), value: outline.rows)
        }
        .modifier(Autoscroll(direction: drop.autoscroll))
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, fillsWindow ? 14 : 12, for: .scrollContent)
        .contentMargins(.top, fillsWindow ? 28 : 22, for: .scrollContent)
        .contentMargins(.bottom, fillsWindow ? 120 : 12, for: .scrollContent)
        .background { if fillsWindow { Palette.pane.ignoresSafeArea() } }
        .onDrop(of: [.bureauTodos, .bureauListRow], delegate: ListDropDelegate(model: model, drop: drop, outline: outline))
        .overlay(alignment: .topLeading) { dropLine }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drop.area = $0 }
        .safeAreaBar(edge: .bottom, spacing: 0) { if !fillsWindow { footer } }
        .overlay(alignment: .bottom) { if fillsWindow { buttons } }
        .onGeometryChange(for: CGFloat.self) { max(0, 34 - $0.safeAreaInsets.bottom) } action: { bottomGap = $0 }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsSettings) { SettingsView() }
        .alert(deleteTitle, isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { ref in
            Button("Delete", role: .destructive) { delete(ref) }
            Button("Cancel", role: .cancel) {}
        } message: { ref in Text(deleteMessage(ref)) }
    }

    /// Where the project or area being dragged will go.
    @ViewBuilder private var dropLine: some View {
        if let y = drop.line {
            Capsule().fill(Palette.blue).frame(height: 4)
                .overlay(alignment: .leading) { Circle().fill(Palette.blue).frame(width: 12, height: 12).offset(x: -5) }
                .padding(.horizontal, 24)
                .offset(y: y - drop.area.minY - 2)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    /// Everything that isn't a list, along the bottom of an iPhone.
    private var buttons: some View {
        HStack {
            HStack(spacing: 0) {
                barButton("Search", "magnifyingglass") { model.isSearching = true }
                barButton("Trash", "trash") { model.go(to: .trash) }
                barButton("Settings", "gearshape") { showsSettings = true }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 8)
            .frame(height: AddButton.size)
            .modifier(MockupGlass(shape: .capsule))
            Spacer()
            NewMenu(model: model, newProject: newProject, newArea: newArea)
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.leading, 22).padding(.trailing, 26)
        .padding(.bottom, bottomGap)
    }

    private func barButton(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Glyph(symbol, size: 24).foregroundStyle(Palette.ink).frame(width: 54, height: AddButton.size).contentShape(Rectangle())
        }
        .accessibilityLabel(title)
    }

    /// Under the iPad's lists: making a list, the Trash and Settings, quietly.
    private var footer: some View {
        HStack(spacing: 4) {
            Menu {
                Button("New Note", systemImage: "square.and.pencil") { model.newNote() }
                Button("New Project", systemImage: "circle") { newProject() }
                Button("New Area", systemImage: "square.stack") { newArea() }
            } label: { footerIcon("plus") }
                .accessibilityLabel("Add")
            Spacer()
            Button { model.go(to: .trash) } label: { footerIcon("trash") }.accessibilityLabel("Trash")
            Button { showsSettings = true } label: { footerIcon("gearshape") }.accessibilityLabel("Settings")
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12).padding(.vertical, 6)
    }

    private func footerIcon(_ symbol: String) -> some View {
        Glyph(symbol, size: 19).foregroundStyle(Palette.metaIcon).frame(width: 44, height: 44).contentShape(Rectangle())
    }

    // MARK: Rows

    private func row(_ id: ListID) -> some View {
        let n = id == .inbox || id == .today ? library.badge(id) : 0
        let due = id == .today ? library.list(.today).allTodos.count { t in t.isOpen && (t.deadline.map { $0 <= library.today } ?? false) } : 0
        return ListsRow(model: model, list: id, title: id.title(in: library.snapshot), drop: drop, fillsWindow: fillsWindow) { drop in
            Glyph(id.symbol, size: 21).foregroundStyle(drop ? .white : id.tint)
        } trailing: { drop in
            HStack(spacing: 12) {
                if due > 0 {
                    Text("\(due)").type(14, .semibold).foregroundStyle(.white)
                        .padding(.horizontal, 8).frame(minHeight: 21)
                        .background(Capsule().fill(Palette.badge))
                        .contentTransition(.numericText(value: Double(due)))
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityLabel("\(due) due")
                }
                if n > 0 {
                    Text("\(n)").font(.body).foregroundStyle(drop ? .white : Palette.muted).monospacedDigit()
                        .contentTransition(.numericText(value: Double(n)))
                }
            }
            .animation(Motion.rows(reduce: reduceMotion), value: [n, due])
        }
    }

    private func noteRow(_ id: ListID, in s: LibrarySnapshot) -> some View {
        let notes = s.notes(in: id), isNew = id == .journal && notes.contains { $0.readAt == nil }
        return ListsRow(model: model, list: id, title: id.title(in: s), drop: drop, fillsWindow: fillsWindow) { _ in
            Glyph(id.symbol, size: 21).foregroundStyle(id == .journal ? Color(light: Palette.journal, dark: Color(hex: 0x8F8BF0)) : id.tint)
        } trailing: { _ in
            Group {
                if isNew { Text("New").foregroundStyle(Palette.needsYou).fontWeight(.medium) }
                else if id == .notes, !notes.isEmpty {
                    Text("\(notes.count)").foregroundStyle(Palette.muted).monospacedDigit().contentTransition(.numericText(value: Double(notes.count)))
                }
            }
            .font(.body)
            .animation(Motion.rows(reduce: reduceMotion), value: notes.count)
        }
    }

    @ViewBuilder private func outlineRow(_ row: SidebarOutline.Row, in s: LibrarySnapshot) -> some View {
        switch row {
        case .project(let id, _):
            if let p = s.project(id) {
                let progress = library.progress(of: id)
                ListsRow(model: model, list: .project(id), title: p.title.isEmpty ? "New Project" : p.title, drop: drop, fillsWindow: fillsWindow,
                         color: Palette.projectText) { drop in
                    ProgressPie(done: progress.done, total: progress.total, tint: drop ? .white : Palette.blue, lineWidth: 1.9)
                        .frame(width: 17, height: 17).frame(width: 21)
                        .animation(.spring(duration: 0.6, bounce: 0.2), value: progress.done)
                } trailing: { _ in EmptyView() }
                .opacity(p.isSomeday ? 0.5 : 1)
                .modifier(SwipeToDelete(list: .project(id), title: "Delete Project", drop: drop) { askToDelete(RecordRef(.project, id)) })
            }
        case .area(let id):
            if let a = s.area(id) {
                let hides = collapsed.contains(id), has = s.projects.contains { $0.area == id && $0.isOpen }
                ListsRow(model: model, list: .area(id), title: a.title.isEmpty ? "New Area" : a.title, drop: drop, fillsWindow: fillsWindow, weight: .bold,
                         collapse: has ? (hides, { toggle(id) }) : nil) { drop in
                    Glyph(areaSymbol(a.title), size: 21).foregroundStyle(drop ? .white : Palette.metaIcon)
                } trailing: { _ in
                    if has, fillsWindow {
                        // Tapping the area shows and hides its projects, so its own page has a button.
                        Button { model.go(to: .area(id)) } label: {
                            Image(systemName: "arrow.right").font(.subheadline.weight(.medium)).foregroundStyle(Palette.metaIcon)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).padding(.trailing, -12)
                    } else if hides, has {
                        Button { toggle(id) } label: {
                            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Show Projects")
                        .padding(.trailing, -12)
                    }
                }
                .modifier(SwipeToDelete(list: .area(id), title: "Delete Area", drop: drop) { askToDelete(RecordRef(.area, id)) })
            }
        case .gap:
            Color.clear.frame(height: 12).accessibilityHidden(true)
        }
    }

    // MARK: Changes

    private func toggle(_ area: UUID) {
        withAnimation(Motion.rows(reduce: reduceMotion)) {
            collapsedAreas = collapsed.symmetricDifference([area]).intersection(library.snapshot.areas.map(\.id))
                .map(\.uuidString).sorted().joined(separator: ",")
        }
    }

    private func openTodos(in ref: RecordRef) -> Int {
        let s = library.snapshot
        guard ref.type == .area else { return library.openTodos(inProject: ref.id).count }
        return s.todos.count { t in t.isOpen && (s.projectID(of: t).map { s.project($0)?.area == ref.id } ?? (t.area == ref.id)) }
    }

    /// Something empty goes at once; it can be put back from the Trash.
    private func askToDelete(_ ref: RecordRef) {
        let hasProjects = ref.type == .area && library.snapshot.projects.contains { $0.area == ref.id }
        if hasProjects || openTodos(in: ref) > 0 { deleting = ref } else { delete(ref) }
    }

    private func delete(_ ref: RecordRef) {
        model.flushEdits()
        withAnimation(Motion.rows(reduce: reduceMotion)) { model.session.deleteList(ref) }
    }

    private var deleteTitle: String {
        guard let deleting else { return "" }
        let list: ListID = deleting.type == .area ? .area(deleting.id) : .project(deleting.id), title = list.title(in: library.snapshot)
        return title.isEmpty ? "Delete this \(deleting.type == .area ? "area" : "project")?" : "Delete “\(title)”?"
    }

    private func deleteMessage(_ ref: RecordRef) -> String {
        let todos = openTodos(in: ref), projects = ref.type == .area ? library.snapshot.projects.count { $0.area == ref.id && $0.isOpen } : 0
        let parts = [projects > 0 ? "\(projects) project\(projects == 1 ? "" : "s")" : nil, todos > 0 ? "\(todos) open to-do\(todos == 1 ? "" : "s")" : nil]
            .compactMap(\.self)
        return parts.isEmpty ? "What’s in it goes to the Trash too. You can put it all back from there."
            : "Its \(parts.joined(separator: " and ")) go to the Trash too. You can put it all back from there."
    }

    private func newProject() {
        let area: UUID? = switch model.shown {
        case .area(let a): a
        case .project(let p): library.snapshot.project(p)?.area
        default: nil
        }
        guard let id = library.addProject("", area: area, undo: model.undo) else { return }
        model.renaming = RecordRef(.project, id)
        model.go(to: .project(id))
    }

    private func newArea() {
        guard let id = library.addArea("", undo: model.undo) else { return }
        model.renaming = RecordRef(.area, id)
        model.go(to: .area(id))
    }
}

/// A list's row (.l): goes there when tapped, takes to-dos dropped on it, and opens a window of its own on the iPad.
private struct ListsRow<Icon: View, Trailing: View>: View {
    let model: ScreenModel
    let list: ListID
    let title: String
    let drop: ListDrop
    let fillsWindow: Bool
    var weight = Font.Weight.regular
    var color = Palette.ink
    /// An area's projects: whether they're hidden, and showing or hiding them.
    var collapse: (hides: Bool, toggle: () -> Void)?
    /// Both are told whether to-dos are being held over the row, which turns it blue.
    @ViewBuilder let icon: (Bool) -> Icon
    @ViewBuilder let trailing: (Bool) -> Trailing
    private var targeted: Bool { drop.target == list }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    init(model: ScreenModel, list: ListID, title: String, drop: ListDrop, fillsWindow: Bool, weight: Font.Weight = .regular, color: Color = Palette.ink,
         collapse: (hides: Bool, toggle: () -> Void)? = nil,
         @ViewBuilder icon: @escaping (Bool) -> Icon, @ViewBuilder trailing: @escaping (Bool) -> Trailing) {
        self.model = model
        self.list = list
        self.title = title
        self.drop = drop
        self.fillsWindow = fillsWindow
        self.weight = weight
        self.color = color
        self.collapse = collapse
        self.icon = icon
        self.trailing = trailing
    }

    var body: some View {
        let selected = !fillsWindow && model.shown == list
        HStack(spacing: 12) {
            icon(targeted)
            Text(title).font(.body.weight(targeted || (selected && weight == .regular) ? .semibold : weight))
                .foregroundStyle(targeted ? .white : color).lineLimit(1)
            if fillsWindow, let collapse {
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(targeted ? .white : Palette.muted)
                    .rotationEffect(.degrees(collapse.hides ? -90 : 0))
                    .padding(.leading, -4)
            }
            Spacer(minLength: 4)
            trailing(targeted)
        }
        .padding(.horizontal, fillsWindow ? 10 : 12)
        .frame(minHeight: fillsWindow ? 46 : 44)
        .contentShape(Rectangle())
        .onTapGesture(perform: tap)
        .modifier(PressedRow(isOn: selected, isTargeted: targeted))
        .animation(.spring(duration: 0.25, bounce: 0.25), value: targeted)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drop.frames[list] = $0 }
        .onDisappear { drop.frames[list] = nil }
        .sensoryFeedback(.selection, trigger: targeted) { _, on in on }
        .contextMenu {
            if supportsMultipleWindows {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") { openWindow(value: list) }
            }
            if let collapse {
                if fillsWindow { Button("Open Area", systemImage: "arrow.right") { model.go(to: list) } }
                Button(collapse.hides ? "Show Projects" : "Hide Projects", systemImage: "chevron.down", action: collapse.toggle)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(collapse.map { $0.hides ? "Projects hidden" : "Projects shown" } ?? "")
        .accessibilityAction { tap() }
        .accessibilityActions {
            if let collapse {
                if fillsWindow { Button("Open Area") { model.go(to: list) } }
                else { Button(collapse.hides ? "Show Projects" : "Hide Projects", action: collapse.toggle) }
            }
        }
    }

    private func tap() {
        // A tap anywhere puts away a Delete button left showing.
        if drop.swiped != nil { drop.swiped = nil }
        else if fillsWindow, let collapse { collapse.toggle() }
        else { model.go(to: list) }
    }
}

/// Swiping a project or area to the left uncovers Delete, as in Apple's lists; swiping on across does it.
private struct SwipeToDelete: ViewModifier {
    let list: ListID
    let title: String
    let drop: ListDrop
    let delete: () -> Void
    @State private var x: CGFloat = 0
    @State private var start: CGFloat?
    @State private var width: CGFloat = 0
    @State private var far = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let open: CGFloat = 84

    func body(content: Content) -> some View {
        content
            .offset(x: x)
            .background(alignment: .trailing) {
                if x < 0 {
                    Button(action: act) {
                        RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.due)
                            .overlay(alignment: far ? .leading : .center) {
                                Glyph("trash", size: 21).foregroundStyle(.white).padding(.horizontal, far ? 26 : 0)
                                    .scaleEffect(min(1, -x / Self.open))
                            }
                    }
                    .buttonStyle(.plain)
                    .frame(width: max(0, -x - 6)).padding(.vertical, 1)
                    .accessibilityLabel(title)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .gesture(SidewaysPan(changed: follow, ended: release))
            .onChange(of: drop.swiped) { _, now in if now != list, x != 0, start == nil { settle(0) } }
            .sensoryFeedback(.impact(weight: .medium), trigger: far) { _, now in now }
            .accessibilityAction(named: title, delete)
    }

    private func follow(_ dx: CGFloat) {
        if start == nil { start = x; drop.swiped = list }
        withAnimation(Motion.follow) { x = min(0, (start ?? 0) + dx) }
        let now = -x > width * 0.6
        if now != far { withAnimation(.spring(duration: 0.25, bounce: 0.3)) { far = now } }
    }

    private func release(_ dx: CGFloat, _ velocity: CGFloat) {
        start = nil
        if far { act(); return }
        let opens = x + velocity * 0.12 < -Self.open / 2
        settle(opens ? -Self.open : 0)
        if !opens, drop.swiped == list { drop.swiped = nil }
    }

    private func act() {
        far = false
        settle(0)
        drop.swiped = nil
        delete()
    }

    private func settle(_ to: CGFloat) { withAnimation(Motion.release(reduce: reduceMotion)) { x = to } }
}

private extension UTType {
    /// A project or area being moved in the sidebar. Declared in project.yml.
    nonisolated static let bureauListRow = UTType(exportedAs: "com.merimerimeri.bureau.list-row")
}

/// What's being dragged over the lists: to-dos held over one of them, or a project or area on its way somewhere else.
@Observable
private final class ListDrop {
    var target: ListID?
    /// The row whose Delete button is showing.
    var swiped: ListID?
    /// Where the line is, in the window.
    var line: CGFloat?
    var autoscroll = 0
    /// What was last picked up here.
    @ObservationIgnored var moving: SidebarOutline.Row?
    /// What a project or area dragged from here carries, to tell it from another window's.
    @ObservationIgnored let window = Data(UUID().uuidString.utf8)
    @ObservationIgnored var frames: [ListID: CGRect] = [:]
    @ObservationIgnored var area: CGRect = .zero

    /// The list to-dos can be let go over. The notes' lists don't take them.
    func list(at p: CGPoint) -> ListID? { frames.first { $0.value.contains(p) && !$0.key.isNotes }?.key }

    /// The gap between rows nearest a height: the index of the row after it, and where the line goes.
    func gap(at y: CGFloat, in rows: [SidebarOutline.Row]) -> (index: Int, y: CGFloat)? {
        var end: (Int, CGFloat)?
        for (i, r) in rows.enumerated() {
            guard let id = r.list, let f = frames[id] else { continue }
            if y < f.midY { return (i, f.minY) }
            end = (i + 1, f.maxY)
        }
        return end
    }

    func clear() {
        if target != nil { target = nil }
        if line != nil { withAnimation(.easeOut(duration: 0.15)) { line = nil } }
        if autoscroll != 0 { autoscroll = 0 }
    }
}

private extension SidebarOutline.Row {
    var list: ListID? {
        switch self {
        case .project(let id, _): .project(id)
        case .area(let id): .area(id)
        case .gap: nil
        }
    }
}

/// To-dos let go over a list go into it, and projects and areas go where the line is. Both are moves, so there's no
/// green plus.
private struct ListDropDelegate: DropDelegate {
    let model: ScreenModel
    let drop: ListDrop
    let outline: SidebarOutline

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.bureauTodos, .bureauListRow]) }
    func dropExited(info: DropInfo) { drop.clear() }

    private func point(_ info: DropInfo) -> CGPoint { CGPoint(x: info.location.x + drop.area.minX, y: info.location.y + drop.area.minY) }
    private func movesRow(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.bureauListRow]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let p = point(info)
        let list = drop.list(at: p)
        // Only where letting go is a drop: elsewhere nothing says it ended, and it would scroll on.
        let edge = list == nil && !movesRow(info) ? 0 : p.y < drop.area.minY + 60 ? -1 : p.y > drop.area.maxY - 60 ? 1 : 0
        if edge != drop.autoscroll { drop.autoscroll = edge }
        if movesRow(info) {
            let y = drop.gap(at: p.y, in: outline.rows)?.y
            if y != drop.line { withAnimation(.spring(duration: 0.22, bounce: 0.2)) { drop.line = y } }
            return DropProposal(operation: y == nil ? .cancel : .move)
        }
        if list != drop.target { drop.target = list }
        return DropProposal(operation: list == nil ? .cancel : .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        let p = point(info)
        defer { drop.clear() }
        if movesRow(info) {
            guard let moving = drop.moving, let from = outline.rows.firstIndex(of: moving), let gap = drop.gap(at: p.y, in: outline.rows),
                  let move = outline.move(from: from, to: gap.index), let provider = info.itemProviders(for: [.bureauListRow]).first else { return false }
            drop.moving = nil
            // Only within this window: another's row isn't this one's to move.
            provider.loadDataRepresentation(forTypeIdentifier: UTType.bureauListRow.identifier) { [model, window = drop.window] data, _ in
                guard data == window else { return }
                Task { @MainActor in model.library.apply(move, undo: model.undo) }
            }
            return true
        }
        guard let list = drop.list(at: p) else { return false }
        let providers = info.itemProviders(for: [.bureauTodos])
        Task {
            let ids = await providers.todoIDs()
            if !ids.isEmpty { _ = model.drop(ids, onto: list) }
        }
        return true
    }
}

/// Grey when it's the list shown, blue and slightly larger while to-dos are held over it.
private struct PressedRow: ViewModifier {
    let isOn: Bool
    let isTargeted: Bool

    func body(content: Content) -> some View {
        content
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(isTargeted ? Palette.blue : isOn ? Palette.sidebarSelection : .clear)
            }
            .scaleEffect(isTargeted ? 1.02 : 1)
    }
}
