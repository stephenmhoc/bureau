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
    @SceneStorage("collapsedAreas") private var folded = ""
    @State private var showsSettings = false
    @State private var bottomGap: CGFloat = 0
    @State private var search = SearchReveal()
    @State private var drop = ListDrop()
    /// A project's ring grows with the text, as the other icons do.
    @ScaledMetric private var pie: CGFloat = 17
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.accessibilitySwitchControlEnabled) private var switchControl

    private var library: Library { model.library }
    private var order: SidebarOrder { .shared }

    var body: some View {
        let s = library.snapshot
        let outline = SidebarOutline(s, arrangement: order.arrangement, collapsed: FoldedLists(folded).lists, inbox: library.hasInbox, trash: fillsWindow)
        // A stack rather than a `List`, whose rows turn down to-dos being moved onto them.
        ScrollView {
            VStack(spacing: 0) {
                if fillsWindow { Color.clear.frame(height: SearchReveal.space).accessibilityHidden(true) }
                ForEach(outline.rows, id: \.self) { r in
                    if case .list(let id, _) = r {
                        let row = row(id, in: s, folds: outline.hasFolded(id)).padding(.leading, CGFloat(outline.depth(of: id)) * 18)
                        if outline.canMove(id) { row.onDrag { provider(for: r) } } else { row }
                    } else {
                        Color.clear.frame(height: 12).accessibilityHidden(true)
                    }
                }
            }
            .animation(Motion.rows(reduce: reduceMotion), value: outline.rows)
            // However few lists there are, the field's place at the top can be scrolled away.
            .modifier(FillsAndScrolls(by: fillsWindow ? SearchReveal.space : 0))
        }
        .modifier(Autoscroll(direction: drop.autoscroll, start: fillsWindow && !search.isAlwaysShown ? SearchReveal.space : 0))
        .scrollTargetBehavior(SearchSnap(space: fillsWindow ? SearchReveal.space : 0))
        .onScrollGeometryChange(for: ScrollPlace.self) { ScrollPlace($0) } action: { old, new in
            if fillsWindow { search.scrolled(from: old, to: new, byDrag: drop.autoscroll != 0) }
        }
        .onChange(of: voiceOver || switchControl, initial: true) { _, on in search.isAlwaysShown = on }
        .scrollIndicators(.hidden)
        .contentMargins(.horizontal, fillsWindow ? 14 : 12, for: .scrollContent)
        .contentMargins(.top, fillsWindow ? 28 : 22, for: .scrollContent)
        .contentMargins(.bottom, fillsWindow ? AddButton.size + 20 : 12, for: .scrollContent)
        .background { if fillsWindow { Palette.pane.ignoresSafeArea() } }
        .overlay(alignment: .topLeading) { dropLine }
        .overlay(alignment: .top) { if fillsWindow { ListsSearchField(reveal: search) { model.isSearching = true } } }
        .overlay(alignment: .bottomTrailing) {
            if fillsWindow { ListsAddButton(model: model).buttonStyle(.plain).padding(.trailing, 26).padding(.bottom, bottomGap) }
        }
        .overlay(alignment: .bottomLeading) { if fillsWindow { settingsButton.padding(.leading, 26).padding(.bottom, bottomGap) } }
        .safeAreaBar(edge: .bottom, spacing: 0) { if !fillsWindow { footer } }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        // Outside the bar, or something held over them would leave the lists: they'd neither scroll on nor take it.
        .onDrop(of: [.bureauTodos, .bureauListRow], delegate: ListDropDelegate(model: model, drop: drop, outline: outline, bottomEdge: fillsWindow ? 100 : 60))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { drop.area = $0 }
        .onGeometryChange(for: CGFloat.self) { max(0, 34 - $0.safeAreaInsets.bottom) } action: { bottomGap = $0 }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .sheet(isPresented: $showsSettings) { SettingsView() }
    }

    private func provider(for row: SidebarOutline.Row) -> NSItemProvider {
        drop.moving = row
        let provider = NSItemProvider()
        provider.registerDataRepresentation(for: .bureauListRow, visibility: .ownProcess) { [window = drop.window] done in
            done(window, nil)
            return nil
        }
        return provider
    }

    /// Where the list being dragged will go.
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

    /// At the bottom left of an iPhone's lists, across from the add button and level with its middle.
    private var settingsButton: some View {
        Button { showsSettings = true } label: {
            Glyph("gearshape", size: 21).foregroundStyle(Palette.ink).frame(width: 48, height: 48).contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(MockupGlass(shape: .circle))
        .frame(height: AddButton.size)
        .accessibilityLabel("Settings")
    }

    /// Under the iPad's lists: making a list, the Trash and Settings, quietly.
    private var footer: some View {
        HStack(spacing: 4) {
            Menu {
                Button("New Note", systemImage: "square.and.pencil") { model.newNote() }
                NewListItems(model: model)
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

    /// - Parameter folds: whether what's under it is hidden, or nil when nothing is.
    @ViewBuilder private func row(_ id: ListID, in s: LibrarySnapshot, folds: Bool?) -> some View {
        switch id {
        case .project(let id): if let p = s.project(id) { projectRow(p) }
        case .area(let id): if let a = s.area(id) { areaRow(a, folds) }
        case .folder(let id): if let f = s.folder(id) { folderRow(f, folds) }
        default: builtInRow(id, folds)
        }
    }

    private func builtInRow(_ id: ListID, _ folds: Bool?) -> some View {
        let n = id == .inbox || id == .today ? library.badge(id) : 0
        let due = id == .today ? library.list(.today).allTodos.count { t in t.isOpen && (t.deadline.map { $0 <= library.today } ?? false) } : 0
        let spoken = id.title(in: library.snapshot)
        return ListsRow(model: model, list: id, title: id.partTitle ?? spoken, spoken: spoken, drop: drop, fillsWindow: fillsWindow,
                        collapse: fold(id, folds, "Folders", byTap: false)) { drop in
            Glyph(id.symbol, size: 21).foregroundStyle(drop ? .white : id == .journal ? Color(light: Palette.journal, dark: Color(hex: 0x8F8BF0)) : id.tint)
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
            if let folds { chevron(id, folds).accessibilityHidden(true) }
        }
    }

    private func folderRow(_ f: Folder, _ folds: Bool?) -> some View {
        ListsRow(model: model, list: .folder(f.id), title: f.name, drop: drop, fillsWindow: fillsWindow, collapse: fold(.folder(f.id), folds, "Folders", byTap: false)) { _ in
            Glyph("folder", size: 21).foregroundStyle(Palette.note)
        } trailing: { _ in
            if let folds { chevron(.folder(f.id), folds).accessibilityHidden(true) }
        }
        .modifier(SwipeToDelete(list: .folder(f.id), title: "Delete Folder", drop: drop) { model.askToDeleteList(f.ref) })
    }

    private func fold(_ id: ListID, _ hides: Bool?, _ what: String, byTap: Bool) -> Fold? {
        hides.map { hides in Fold(hides: hides, title: "\(hides ? "Show" : "Hide") \(what)", byTap: byTap) { toggle(id) } }
    }

    private func projectRow(_ p: Project) -> some View {
        let progress = library.progress(of: p.id)
        return ListsRow(model: model, list: .project(p.id), title: p.title.isEmpty ? "New Project" : p.title, drop: drop, fillsWindow: fillsWindow,
                        color: Palette.projectText) { drop in
            ProgressPie(done: progress.done, total: progress.total, tint: drop ? .white : Palette.blue, lineWidth: 1.9)
                .frame(width: pie, height: pie).frame(width: pie * 21 / 17)
                .animation(.spring(duration: 0.45, bounce: 0.2), value: progress.done)
        } trailing: { _ in EmptyView() }
        .modifier(SwipeToDelete(list: .project(p.id), title: "Delete Project", drop: drop) { model.askToDeleteList(p.ref) })
    }

    private func areaRow(_ a: Area, _ folds: Bool?) -> some View {
        ListsRow(model: model, list: .area(a.id), title: a.title.isEmpty ? "New Area" : a.title, drop: drop, fillsWindow: fillsWindow, weight: .bold,
                 collapse: fold(.area(a.id), folds, "Lists", byTap: true)) { drop in
            Glyph(areaSymbol(a.title), size: 21).foregroundStyle(drop ? .white : Palette.metaIcon)
        } trailing: { _ in
            if let folds { foldButton(.area(a.id), folds).accessibilityHidden(true) }
        }
        .modifier(SwipeToDelete(list: .area(a.id), title: "Delete Area", drop: drop) { model.askToDeleteList(a.ref) })
    }

    /// On an iPhone tapping the row shows and hides what's under it, so its own page has a button. On an iPad it's the
    /// other way round. The row's own actions say the same, so it isn't read out.
    @ViewBuilder private func foldButton(_ id: ListID, _ hides: Bool) -> some View {
        if fillsWindow {
            Button { model.go(to: id) } label: {
                Image(systemName: "arrow.right").font(.subheadline.weight(.medium)).foregroundStyle(Palette.metaIcon)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain).padding(.trailing, -12)
        } else if hides { chevron(id, hides) }
    }

    /// Shows and hides what's under a row whose tap goes to its page.
    private func chevron(_ id: ListID, _ hides: Bool) -> some View {
        Button { toggle(id) } label: {
            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
                .rotationEffect(.degrees(hides ? -90 : 0))
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.trailing, -12)
    }

    // MARK: Changes

    private func toggle(_ id: ListID) {
        withAnimation(Motion.rows(reduce: reduceMotion)) {
            var f = FoldedLists(folded)
            f.lists.formSymmetricDifference([id])
            folded = f.stored(in: library.snapshot)
        }
    }
}

/// How far the lists are scrolled, and how far they can be.
private struct ScrollPlace: Equatable {
    var y: CGFloat
    var end: CGFloat

    init(_ g: ScrollGeometry) {
        y = g.contentOffset.y + g.contentInsets.top
        // The container is what's left inside the insets.
        end = g.contentSize.height - g.containerSize.height
    }
}

/// Where the search field above an iPhone's lists is. At rest it's scrolled out of sight, as in Mail; pulling down at the top
/// uncovers it, and so does scrolling up anywhere else, where it floats over the lists until they go down again.
@MainActor @Observable
private final class SearchReveal {
    /// What the field takes up above the first list.
    static let space: CGFloat = 44

    /// Floating at the top, wherever the lists are.
    private(set) var isShown = false
    /// How much of its place has been scrolled away. Less than nothing while the lists are pulled past their top.
    private(set) var hidden = space
    /// For those who can't come upon it by scrolling.
    var isAlwaysShown = false { didSet { if isAlwaysShown { isShown = true } } }
    /// Where the lists last turned round.
    @ObservationIgnored private var turn: CGFloat = 0
    @ObservationIgnored private var goesDown = true

    func scrolled(from old: ScrollPlace, to new: ScrollPlace, byDrag: Bool) {
        let place = min(new.y, Self.space)
        if place != hidden { hidden = place }
        // Nor for the bounce back from past the end, or a change in what there is to scroll.
        guard !isAlwaysShown, !byDrag, new.end == old.end, new.y != old.y, old.y < old.end else { return }
        if new.y <= 0 { return show(true, turningAt: new.y) }
        let down = new.y > old.y
        if down != goesDown { (goesDown, turn) = (down, old.y) }
        if down, new.y - turn > 6 { show(false) } else if !down, turn - new.y > 14 { show(true) }
    }

    private func show(_ on: Bool, turningAt y: CGFloat? = nil) {
        if let y { (turn, goesDown) = (y, false) }
        if on != isShown { isShown = on }
    }
}

/// The field's place is never left half scrolled away.
private struct SearchSnap: ScrollTargetBehavior {
    let space: CGFloat

    func updateTarget(_ target: inout ScrollTarget, context: TargetContext) {
        let y = target.rect.minY
        guard y > 0, y < space else { return }
        target.rect.origin.y = context.velocity.dy < 0 || context.velocity.dy == 0 && y < space / 2 ? 0 : space
    }
}

/// Makes what's in a scroll view at least as tall as it is, and a little more.
private struct FillsAndScrolls: ViewModifier {
    let by: CGFloat

    func body(content: Content) -> some View {
        ZStack(alignment: .top) {
            if by > 0 { Color.clear.containerRelativeFrame(.vertical) { height, _ in height + by }.accessibilityHidden(true) }
            content
        }
    }
}

private struct ListsSearchField: View {
    let reveal: SearchReveal
    let search: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let isShown = reveal.isShown, hidden = reveal.hidden, space = SearchReveal.space
        let isSeen = isShown || hidden < space / 2
        Button(action: search) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").font(.system(size: 18, weight: .medium)).foregroundStyle(.primary)
                Text("Search").font(.body).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(MockupGlass(shape: .capsule))
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, 20).padding(.top, 8)
        .opacity(isShown ? 1 : max(0, 1 - hidden / space))
        .offset(y: isShown ? max(0, hidden) : 0)
        .animation(Motion.release(reduce: reduceMotion), value: isShown)
        .offset(y: -hidden)
        .allowsHitTesting(isSeen)
        .accessibilityHidden(!isSeen)
    }
}

/// Whether what's under a list is hidden, and hiding or showing it.
private struct Fold {
    let hides: Bool
    let title: String
    /// Whether tapping the row does it on an iPhone, as for an area, rather than going to its page.
    var byTap = true
    let toggle: () -> Void
}

/// A list's row (.l): goes there when tapped, takes to-dos dropped on it, and opens a window of its own on the iPad.
private struct ListsRow<Icon: View, Trailing: View>: View {
    let model: ScreenModel
    let list: ListID
    let title: String
    /// Read out in place of the title, where that leaves out whose it is.
    let spoken: String
    let drop: ListDrop
    let fillsWindow: Bool
    var weight = Font.Weight.regular
    var color = Palette.ink
    var collapse: Fold?
    /// Both are told whether to-dos are being held over the row, which turns it blue.
    @ViewBuilder let icon: (Bool) -> Icon
    @ViewBuilder let trailing: (Bool) -> Trailing
    private var targeted: Bool { drop.target == list }
    /// Not a project on an iPhone, whose page has it: a menu here opens over the rows it's being dragged past.
    private var takesFolders: Bool { switch list { case .area, .areaNotes: true; case .project: !fillsWindow; default: false } }
    @Environment(\.openWindow) private var openWindow
    @Environment(\.supportsMultipleWindows) private var supportsMultipleWindows

    init(model: ScreenModel, list: ListID, title: String, spoken: String? = nil, drop: ListDrop, fillsWindow: Bool, weight: Font.Weight = .regular, color: Color = Palette.ink,
         collapse: Fold? = nil,
         @ViewBuilder icon: @escaping (Bool) -> Icon, @ViewBuilder trailing: @escaping (Bool) -> Trailing) {
        self.model = model
        self.list = list
        self.title = title
        self.spoken = spoken ?? title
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
                .foregroundStyle(targeted ? .white : color).lineLimit(1).accessibilityLabel(spoken)
            if fillsWindow, let collapse, collapse.byTap {
                Image(systemName: "chevron.down").font(.caption.weight(.bold)).foregroundStyle(targeted ? .white : Palette.muted)
                    .rotationEffect(.degrees(collapse.hides ? -90 : 0))
                    .padding(.leading, -4)
                    .accessibilityHidden(true)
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
                if fillsWindow, collapse.byTap { Button("Open \(title)", systemImage: "arrow.right") { model.go(to: list) } }
                Button(collapse.title, systemImage: "chevron.down", action: collapse.toggle)
            }
            if case .area(let id) = list, let area = model.library.snapshot.area(id) { AreaBlogMenu(area: area, undo: model.undo) }
            if takesFolders { Button("New Folder", systemImage: "folder.badge.plus") { model.newFolder(in: NotePlace(list)) } }
            if case .folder(let id) = list, let folder = model.library.snapshot.folder(id) { model.menu(for: folder) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityValue(collapse.map { "\($0.byTap ? "Lists" : "Folders") \($0.hides ? "hidden" : "shown")" } ?? "")
        .accessibilityAction { tap() }
        .accessibilityActions {
            if let collapse {
                if fillsWindow, collapse.byTap { Button("Open \(title)") { model.go(to: list) } }
                else { Button(collapse.title, action: collapse.toggle) }
            }
        }
    }

    private func tap() {
        // A tap anywhere puts away a Delete button left showing.
        if drop.swiped != nil { drop.swiped = nil }
        else if let collapse, fillsWindow, collapse.byTap { collapse.toggle() }
        else { model.go(to: list) }
    }
}

/// Swiping a project, area or folder to the left uncovers Delete, as in Apple's lists; swiping on across does it.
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
    /// A list being moved in the sidebar. Declared in project.yml.
    nonisolated static let bureauListRow = UTType(exportedAs: "com.merimerimeri.bureau.list-row")
}

/// What's being dragged over the lists: to-dos held over one of them, or a list on its way somewhere else.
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
    /// What a list dragged from here carries, to tell it from another window's.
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
            if y < f.midY {
                // In a space, the upper half is the end of what's above it.
                if let end, end.0 < i, y < (end.1 + f.minY) / 2 { return end }
                return (i, f.minY)
            }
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

/// To-dos let go over a list go into it, and lists go where the line is. Both are moves, so there's no
/// green plus.
private struct ListDropDelegate: DropDelegate {
    let model: ScreenModel
    let drop: ListDrop
    let outline: SidebarOutline
    /// How far from the bottom it starts to scroll: from the buttons on an iPhone.
    let bottomEdge: CGFloat

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.bureauTodos, .bureauListRow]) }
    func dropExited(info: DropInfo) { drop.clear() }

    private func point(_ info: DropInfo) -> CGPoint { CGPoint(x: info.location.x + drop.area.minX, y: info.location.y + drop.area.minY) }
    private func movesRow(_ info: DropInfo) -> Bool { info.hasItemsConforming(to: [.bureauListRow]) }

    /// Where what's being moved goes, if it can go there.
    private func move(at y: CGFloat) -> (move: SidebarOutline.Move, line: CGFloat)? {
        guard let moving = drop.moving, let from = outline.rows.firstIndex(of: moving), let gap = drop.gap(at: y, in: outline.rows),
              let move = outline.move(from: from, to: gap.index) else { return nil }
        return (move, gap.y)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let p = point(info)
        let list = drop.list(at: p)
        // Only where letting go is a drop: elsewhere nothing says it ended, and it would scroll on.
        let edge = list == nil && !movesRow(info) ? 0 : p.y < drop.area.minY + 60 ? -1 : p.y > drop.area.maxY - bottomEdge ? 1 : 0
        if edge != drop.autoscroll { drop.autoscroll = edge }
        if movesRow(info) {
            let y = move(at: p.y)?.line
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
            guard let move = move(at: p.y)?.move, let provider = info.itemProviders(for: [.bureauListRow]).first else { return false }
            drop.moving = nil
            // Only within this window: another's row isn't this one's to move.
            provider.loadDataRepresentation(forTypeIdentifier: UTType.bureauListRow.identifier) { [model, window = drop.window] data, _ in
                guard data == window else { return }
                Task { @MainActor in SidebarOrder.shared.apply(move, in: model.library, undo: model.undo) }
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
