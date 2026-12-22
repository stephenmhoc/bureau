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
                footer
            }
            .animation(Motion.rows(reduce: reduceMotion), value: outline.rows)
        }
        .modifier(Autoscroll(direction: drop.autoscroll))
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, fillsWindow ? 14 : 12, for: .scrollContent)
        .contentMargins(.top, fillsWindow ? 4 : 22, for: .scrollContent)
        .contentMargins(.bottom, fillsWindow ? 120 : 12, for: .scrollContent)
        .background { if fillsWindow { Palette.pane.ignoresSafeArea() } }
        .onDrop(of: [.bureauTodos, .bureauListRow], delegate: ListDropDelegate(model: model, drop: drop, outline: outline))
        .overlay(alignment: .topLeading) { dropLine }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drop.area = $0 }
        .overlay(alignment: .bottom) { if fillsWindow { buttons } }
        .onGeometryChange(for: CGFloat.self) { max(0, 34 - $0.safeAreaInsets.bottom) } action: { bottomGap = $0 }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsSettings) { SettingsView() }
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

    private var buttons: some View {
        HStack {
            GlassButton(title: "Search", symbol: "magnifyingglass", size: 62) { model.isSearching = true }
            Spacer()
            AddButton(model: model)
        }
        .padding(.leading, 22).padding(.trailing, 26)
        .padding(.bottom, bottomGap)
    }

    /// What the mockups leave room for under the lists: making a list, the Trash and Settings, quietly.
    private var footer: some View {
        HStack(spacing: 4) {
            Menu {
                Button("New Project", systemImage: "circle") { newProject() }
                Button("New Area", systemImage: "square.stack") { newArea() }
            } label: { footerIcon("plus") }
                .accessibilityLabel("New List")
            Spacer()
            Button { model.go(to: .trash) } label: { footerIcon("trash") }.accessibilityLabel("Trash")
            Button { showsSettings = true } label: { footerIcon("gearshape") }.accessibilityLabel("Settings")
        }
        .buttonStyle(.plain)
        // Below the floating buttons on an iPhone, until it's scrolled to.
        .padding(.top, fillsWindow ? 112 : 10)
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
            }
        case .area(let id):
            if let a = s.area(id) {
                let hides = collapsed.contains(id), has = s.projects.contains { $0.area == id && $0.isOpen }
                ListsRow(model: model, list: .area(id), title: a.title.isEmpty ? "New Area" : a.title, drop: drop, fillsWindow: fillsWindow, weight: .bold,
                         collapse: has ? (hides ? "Show Projects" : "Hide Projects", { toggle(id) }) : nil) { drop in
                    Glyph(areaSymbol(a.title), size: 21).foregroundStyle(drop ? .white : Palette.metaIcon)
                } trailing: { _ in
                    if hides, has {
                        Button { toggle(id) } label: {
                            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityLabel("Show Projects")
                        .padding(.trailing, -12)
                    }
                }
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
    var collapse: (title: String, action: () -> Void)?
    /// Both are told whether to-dos are being held over the row, which turns it blue.
    @ViewBuilder let icon: (Bool) -> Icon
    @ViewBuilder let trailing: (Bool) -> Trailing
    private var targeted: Bool { drop.target == list }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    init(model: ScreenModel, list: ListID, title: String, drop: ListDrop, fillsWindow: Bool, weight: Font.Weight = .regular, color: Color = Palette.ink,
         collapse: (title: String, action: () -> Void)? = nil,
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
            Spacer(minLength: 4)
            trailing(targeted)
        }
        .padding(.horizontal, fillsWindow ? 10 : 12)
        .frame(minHeight: fillsWindow ? 46 : 44)
        .contentShape(Rectangle())
        .onTapGesture { model.go(to: list) }
        .modifier(PressedRow(isOn: selected, isTargeted: targeted))
        .animation(.spring(duration: 0.25, bounce: 0.25), value: targeted)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drop.frames[list] = $0 }
        .onDisappear { drop.frames[list] = nil }
        .sensoryFeedback(.selection, trigger: targeted) { _, on in on }
        .contextMenu {
            if supportsMultipleWindows {
                Button("Open in New Window", systemImage: "macwindow.badge.plus") { openWindow(value: list) }
            }
            if let collapse { Button(collapse.title, systemImage: "chevron.down", action: collapse.action) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.go(to: list) }
    }
}

private extension UTType {
    /// A project or area being moved in the sidebar. Declared in project.yml.
    nonisolated static let bureauListRow = UTType(exportedAs: "com.merimerimeri.bureau.list-row")
}

/// What's being dragged over the lists: to-dos held over one of them, or a project or area on its way somewhere else.
@Observable
private final class ListDrop {
    var target: ListID?
    /// Where the line is, in the window.
    var line: CGFloat?
    var autoscroll = 0
    /// What was last picked up here.
    @ObservationIgnored var moving: SidebarOutline.Row?
    /// What a project or area dragged from here carries, to tell it from another window's.
    @ObservationIgnored let window = Data(UUID().uuidString.utf8)
    @ObservationIgnored var frames: [ListID: CGRect] = [:]
    @ObservationIgnored var area: CGRect = .zero

    func list(at p: CGPoint) -> ListID? { frames.first { $0.value.contains(p) }?.key }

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
