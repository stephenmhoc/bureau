import BureauCore
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// One list, as in the mockups: a big title, its sections, rows that open in place as cards, and the add button over
/// the bottom corner. It's a stack in a scroll view rather than a `List`, whose rows can't grow, part or follow a
/// finger the way these do.
struct ListScreen: View {
    @Bindable var model: ScreenModel
    /// The list this screen was made for. On its way out, the model already has the next one.
    let list: ListID
    /// Whether this is a screen of its own, on an iPhone or in a small window.
    let fillsWindow: Bool
    /// Whether there's a sidebar to open from here.
    var hidesSidebar = false
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var showsTitle = false
    /// What it takes, over the safe area, to float things 34pt from the screen's bottom.
    @State private var bottomGap: CGFloat = 0
    @State private var keyboard = KeyboardWatcher()
    @Namespace private var glass

    var body: some View {
        // Under a folder opened from it, it stays as it was.
        let isUnder = model.listTrail.contains(list)
        let dated = library.addingDatedProjects(to: isUnder ? library.list(list) : model.content, of: shownList)
        let content = dated.content
        let trashed = model.session.list == .trash ? library.trashedLists() : []
        let noteSections = library.snapshot.notesUnderTodos(in: shownList), folders = library.snapshot.folders(in: shownList)
        let notes = model.session.list == .today ? library.snapshot.pinnedNotes : noteSections.flatMap(\.notes)
        let finished = model.finishedByAgents(besides: content)
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ListHeader(model: model, list: list).modifier(Dimmed(model: model, isOn: fillsWindow))
                    ForEach(content.projects) { ProjectRow(project: $0, model: model).modifier(Dimmed(model: model, isOn: fillsWindow)) }
                    ForEach(trashed) { TrashedListRow(list: $0, model: model).transition(.opacity) }
                    ForEach(content.sections) { section in
                        if let title = SectionTitle(section, list: shownList, library: library) {
                            SectionHeader(title: title, model: model).modifier(Dimmed(model: model, isOn: fillsWindow))
                        }
                        ForEach(dated.projects[section.kind] ?? []) { ProjectRow(project: $0, model: model).modifier(Dimmed(model: model, isOn: fillsWindow)) }
                        if isDraft(in: section, at: .start) { DraftItem(model: model) }
                        ForEach(section.todos) { todo in
                            TodoItem(todo: todo, model: model)
                                .modifier(Dimmed(model: model, isOn: fillsWindow && model.openTodo != todo.id))
                                .transition(.asymmetric(insertion: .scale(scale: 0.96).combined(with: .opacity), removal: .opacity))
                                .id(todo.id)
                            if isDraft(in: section, at: .after(todo.id)) { DraftItem(model: model) }
                        }
                        if isDraft(in: section, at: .end) { DraftItem(model: model) }
                        if section.kind == .focus, let rest = content.rest { RestRow(rest: rest, model: model).modifier(Dimmed(model: model, isOn: fillsWindow)) }
                    }
                    if let d = model.draft, !content.sections.contains(where: { $0.kind == d.section }) { DraftItem(model: model) }
                    if model.session.list == .today, !content.suggested.isEmpty {
                        SuggestionsTray(todos: content.suggested, model: model).modifier(Dimmed(model: model, isOn: fillsWindow))
                    }
                    if !finished.isEmpty { FinishedByAgents(todos: finished, model: model).modifier(Dimmed(model: model, isOn: fillsWindow)) }
                    if !notes.isEmpty || !folders.isEmpty {
                        Group {
                            if model.session.list == .today { PinnedNotes(notes: notes, model: model) } else if noteSections.isEmpty {
                                ListNotes(notes: [], folders: folders, model: model)
                            } else {
                                ForEach(noteSections) { ListNotes(title: $0.title, notes: $0.notes, folders: folders, model: model) }
                            }
                        }
                        .modifier(Dimmed(model: model, isOn: fillsWindow))
                    }
                    if isEmpty(content), dated.projects.isEmpty, trashed.isEmpty, notes.isEmpty, folders.isEmpty, finished.isEmpty { EmptyList(list: shownList).transition(.opacity) }
                }
                .animation(Motion.rows(reduce: reduceMotion), value: ListLayoutKey(content))
                .animation(Motion.rows(reduce: reduceMotion), value: trashed.map(\.id) + folders.map(\.id) + notes.map(\.id) + finished.map(\.id))
                .background { RowDrag(model: model) }
                .gesture(CirclesPan(isEnabled: model.isSelecting, width: 46) { model.slideSelection(to: $0, began: $1) })
                .frame(maxWidth: 640)
                .padding(.horizontal, fillsWindow ? 16 : 40)
                .padding(.bottom, 130)
                .frame(maxWidth: .infinity)
                // Tapping anywhere around a card closes it.
                .background { Color.clear.contentShape(Rectangle()).onTapGesture { model.close() } }
            }
            .modifier(Autoscroll(direction: model.autoscroll))
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, _ in model.scrolledUnderDrag() }
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 40 } action: { _, new in
                withAnimation(.smooth(duration: 0.16)) { showsTitle = new }
            }
            // The keyboard coming up mustn't cover the card being typed in.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.bottom } action: { old, new in
                guard new < old else { return }
                withAnimation(Motion.card(reduce: reduceMotion)) {
                    if model.draft != nil { scroller.scrollTo(DraftCard.scrollID) } else if let id = model.openTodo { show(id, scroller) }
                }
            }
            // Only as far as it takes.
            .onChange(of: model.draft == nil) { _, none in
                if !none { withAnimation(Motion.card(reduce: reduceMotion)) { scroller.scrollTo(DraftCard.scrollID) } }
            }
            .onChange(of: model.openTodo) { _, id in
                // Only as far as it takes to have the whole card in view.
                if let id { withAnimation(Motion.card(reduce: reduceMotion)) { show(id, scroller) } }
            }
        }
        .onDrop(of: [.bureauTodos], delegate: TodoDropDelegate(model: model))
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.listFrame = $0 }
        .onGeometryChange(for: CGFloat.self) { max(0, 34 - $0.safeAreaInsets.bottom) } action: { bottomGap = $0 }
        .gesture(TwoFingerTap { model.undoLast() })
        .safeAreaBar(edge: .top, spacing: 0) { bar }
        .background(Palette.pane.ignoresSafeArea())
        .overlay { InsertionLine(model: model, inset: fillsWindow ? 16 : 40) }
        .overlay(alignment: .bottom) { bottomBar }
        .overlay(alignment: .bottomTrailing) {
            // Not in the Trash, the Logbook and such, where a new to-do can't be.
            let shows = model.session.defaultPlacement != nil && !model.isSelecting && model.draft == nil && !(fillsWindow && model.openTodo != nil)
            AddButton(model: model)
                .scaleEffect(shows ? 1 : 0.3)
                .opacity(shows ? 1 : 0)
                // The new to-do's card takes over from it at once; it pops back when that's done.
                .animation(shows ? Motion.release(reduce: reduceMotion) : nil, value: shows)
                .allowsHitTesting(shows)
                .accessibilityHidden(!shows)
                .padding(.trailing, 26).padding(.bottom, bottomGap)
                // It waits in its corner, behind the keyboard, rather than riding on it.
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .ignoresSafeArea(.keyboard)
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background { SwipeBackEnabler() }
        .sensoryFeedback(.selection, trigger: model.selection.count)
        .sensoryFeedback(.selection, trigger: model.insertion?.spot)
    }

    /// The list on this screen: the model's, except while folders are open over this one.
    private var shownList: ListID { model.listTrail.contains(list) ? list : model.session.list }

    /// In the largest text a card is taller than the screen, so its bottom would come into view without what matters.
    private func show(_ id: UUID, _ scroller: ScrollViewProxy) {
        if !textSize.isAccessibilitySize { scroller.scrollTo(id) }
        else if model.card?.focus == .reply { scroller.scrollTo(AgentPanel.replyID, anchor: .bottom) }
        else { scroller.scrollTo(id, anchor: .top) }
    }

    // MARK: Bars

    /// The glass buttons at the top (.bar). They melt into each other as what they're for changes.
    private var bar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if model.isSelecting {
                    GlassPill { model.stopSelecting() } label: { Text("Done") }.glassEffectID("leading", in: glass)
                } else if fillsWindow {
                    BackButton(title: model.backTitle(from: list)) { model.leaveList() }.glassEffectID("leading", in: glass)
                } else if hidesSidebar {
                    GlassButton(title: "Lists", symbol: "sidebar.left") { withAnimation(Motion.rows(reduce: reduceMotion)) { model.showsSidebar = true } }
                        .glassEffectID("leading", in: glass)
                }
                Spacer(minLength: 0)
                if model.isSelecting {
                    GlassPill { withAnimation(.snappy) { model.selectAll() } } label: { Text("Select All") }.glassEffectID("trailing", in: glass)
                } else {
                    if !fillsWindow {
                        GlassButton(title: "Search", symbol: "magnifyingglass") { model.isSearching = true }.glassEffectID("search", in: glass)
                    }
                    ListMenu(model: model).glassEffectID("trailing", in: glass)
                }
            }
        }
        .containerCornerOffset(.leading, sizeToFit: true)
        .overlay {
            Text(shownList.title(in: library.snapshot)).font(.headline).foregroundStyle(Palette.ink)
                .opacity(showsTitle ? 1 : 0).offset(y: showsTitle ? 0 : 8).blur(radius: showsTitle ? 0 : 4)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        // The title too, or it runs over the buttons.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .padding(.horizontal, fillsWindow ? 16 : 18)
        .offset(y: fillsWindow ? -4 : 3)
        .frame(height: fillsWindow ? 62 : 56, alignment: .top)
    }

    @ViewBuilder private var bottomBar: some View {
        let shows = model.isSelecting || (!fillsWindow && keyboard.isConnected && model.openTodo != nil)
        ZStack {
            if shows {
                SelectionBar(model: model, showsShortcuts: !fillsWindow && keyboard.isConnected)
                    .transition(reduceMotion ? .opacity : .offset(y: 110).combined(with: .scale(scale: 0.9)))
            }
        }
        .padding(.bottom, bottomGap)
    }

    private func isDraft(in section: ListSection, at spot: TodoDraft.Spot) -> Bool {
        guard let d = model.draft, d.section == section.kind else { return false }
        // The to-do it follows may have gone meanwhile.
        if spot == .end, case .after(let id) = d.spot { return !section.todos.contains { $0.id == id } }
        return d.spot == spot
    }

    private func isEmpty(_ c: ListContent) -> Bool {
        model.draft == nil && c.projects.isEmpty && c.suggested.isEmpty && c.allTodos.isEmpty && model.session.list != .upcoming
    }
}

/// Scrolls a scroll view while something's held near its top or bottom: up for -1, down for 1.
struct Autoscroll: ViewModifier {
    let direction: Int
    @State private var position: ScrollPosition
    @State private var scroll = Box()

    /// - Parameter start: how far down it is at first.
    init(direction: Int, start: CGFloat = 0) {
        self.direction = direction
        _position = State(initialValue: start > 0 ? ScrollPosition(y: start) : ScrollPosition())
    }

    private struct Extent: Equatable { var offset: CGFloat = 0, start: CGFloat = 0, end: CGFloat = 0 }

    /// Moves a little with every frame the screen draws. Not observed: nothing needs drawing again for it.
    private final class Box: NSObject {
        var extent = Extent()
        private var link: CADisplayLink?
        private var move: ((CGFloat) -> Void)?
        private var speed: CGFloat = 0

        func run(_ direction: Int, _ move: @escaping (CGFloat) -> Void) {
            link?.invalidate()
            link = nil
            guard direction != 0 else { return }
            (self.move, speed) = (move, CGFloat(direction) * 440)
            let l = CADisplayLink(target: self, selector: #selector(step))
            l.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            l.add(to: .main, forMode: .common)
            link = l
        }

        @objc private func step(_ l: CADisplayLink) {
            // Not past either end; more may come into being below, so it keeps looking.
            let y = min(max(extent.offset + speed * (l.targetTimestamp - l.timestamp), extent.start), extent.end)
            if y != extent.offset { move?(y) }
        }
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: Extent.self) {
                let start = -$0.contentInsets.top
                return Extent(offset: $0.contentOffset.y, start: start,
                              end: max(start, $0.contentSize.height + $0.contentInsets.bottom - $0.containerSize.height))
            } action: { _, new in scroll.extent = new }
            .onChange(of: direction) { _, new in scroll.run(new) { position.scrollTo(y: $0) } }
            .onDisappear { scroll.run(0) { _ in } }
    }
}

/// On the iPhone the rest of the list steps back behind an open to-do (.dim).
private struct Dimmed: ViewModifier {
    let model: ScreenModel
    let isOn: Bool

    func body(content: Content) -> some View { content.opacity(isOn && model.openTodo != nil ? 0.38 : 1) }
}

extension [NSItemProvider] {
    /// The to-dos being dropped, in the order they were picked up.
    func todoIDs() async -> [UUID] {
        var ids: [UUID] = []
        for p in self { ids += (try? await p.todoDrag())?.ids ?? [] }
        return ids
    }
}

private extension NSItemProvider {
    func todoDrag() async throws -> TodoDrag {
        try await withCheckedThrowingContinuation { c in
            _ = loadTransferable(type: TodoDrag.self) { c.resume(with: $0) }
        }
    }
}

/// To-dos dropped into the list go where the line is.
private struct TodoDropDelegate: DropDelegate {
    let model: ScreenModel

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.bureauTodos]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let p = CGPoint(x: info.location.x + model.listFrame.minX, y: info.location.y + model.listFrame.minY)
        model.dragMoved(to: p, addsTodo: false)
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { model.dragEnded() }

    func performDrop(info: DropInfo) -> Bool {
        model.scrolledUnderDrag()
        let place = model.insertion
        model.dragEnded()
        guard let place, let index = place.isOnRest ? 0 : model.index(of: place) else { return false }
        let providers = info.itemProviders(for: [.bureauTodos])
        Task {
            // What was dropped says what it is; what this window has lifted could be something else. All of them go
            // together, in the list's order, or the order they were picked up in when they're from elsewhere.
            let ids = await providers.todoIDs(), order = model.content.allTodos.map(\.id).filter(ids.contains)
            if place.isOnRest { model.takeOutOfFocus(ids) } else if !ids.isEmpty { model.drop(order.count == ids.count ? order : ids, into: place.section, at: index) }
        }
        return true
    }
}

/// The list's icon and name, and a project's, area's or folder's editable title.
struct ListHeader: View {
    let model: ScreenModel
    let list: ListID
    @Environment(Library.self) private var library
    @State private var title = ""
    /// The title when typing began, or as last saved.
    @State private var before: String?
    @FocusState private var focused: Bool
    @Environment(\.scenePhase) private var scenePhase

    private var record: RecordRef? {
        switch list {
        case .project(let id): RecordRef(.project, id)
        case .area(let id): RecordRef(.area, id)
        case .folder(let id): RecordRef(.folder, id)
        default: nil
        }
    }

    /// Its name as it's kept: a new folder's is empty, and only shown as New Folder.
    private var named: String {
        if case .folder(let id) = list { library.snapshot.folder(id)?.title ?? "" } else { list.title(in: library.snapshot) }
    }

    var body: some View {
        HStack(spacing: 12) {
            icon(list).frame(minWidth: 30, minHeight: 30)
            if let record {
                TextField(record.type == .project ? "New Project" : record.type == .folder ? "New Folder" : "New Area", text: $title)
                    .focused($focused)
                    .submitLabel(.done)
                    .onChange(of: focused) { _, on in if on { before = title } else { save(record) } }
                    .onChange(of: scenePhase) { _, phase in if phase != .active { save(record) } }
                    .onDisappear { save(record) }
                    .onAppear {
                        title = named
                        if model.renaming == record { model.renaming = nil; focused = true }
                    }
                    .onChange(of: named) { _, new in if !focused { title = new } }
                    .onChange(of: model.renaming) { _, new in if new == record { model.renaming = nil; focused = true } }
            } else {
                Text(list.title(in: library.snapshot))
            }
            Spacer(minLength: 0)
        }
        .type(32, .bold)
        .foregroundStyle(Palette.ink)
        .frame(minHeight: 38)
        .padding(.leading, 8)
        .padding(.bottom, 12)
        .contentShape(Rectangle())
        .onTapGesture { model.close() }
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func icon(_ list: ListID) -> some View {
        if case .project(let id) = list {
            let p = library.progress(of: id)
            ProgressPie(done: p.done, total: p.total, lineWidth: 2.8).frame(width: 25, height: 25)
                .animation(.spring(duration: 0.45, bounce: 0.2), value: p.done)
        } else if case .area(let id) = list {
            Glyph(areaSymbol(library.snapshot.area(id)?.title ?? ""), size: 30).foregroundStyle(list.tint)
        } else {
            Glyph(list.titleSymbol, size: 30).foregroundStyle(list.tint)
        }
    }

    private func save(_ record: RecordRef) {
        // Only what was typed: it may have been renamed elsewhere meanwhile.
        guard let before, title != before else { return }
        self.before = title
        let new = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if new != named { library.rename(record, new, undo: model.undo) }
    }
}

/// What a section is called, if anything.
struct SectionTitle: Equatable {
    var text: String
    var symbol: String?
    var tint: Color = Palette.metaIcon
    /// Upcoming's big day number.
    var dayNumber: Int?
    /// Where tapping it goes.
    var link: ListID?

    init?(_ section: ListSection, list: ListID, library: Library) {
        let s = library.snapshot
        switch section.kind {
        case .plain:
            guard let title = section.title, !section.todos.isEmpty else { return nil }
            text = title
        case .focus:
            guard !section.todos.isEmpty else { return nil }
            (text, symbol, tint) = ("Focus", "target", Palette.focus)
        case .evening:
            guard !section.todos.isEmpty else { return nil }
            (text, symbol, tint) = ("This Evening", "moon.fill", Palette.evening)
        case .heading: text = section.title ?? ""
        case .day(let d):
            if list == .logbook {
                text = DayText.logbook(d, today: library.today, calendar: library.calendar)
            } else {
                text = DayText.upcomingWeekday(d, today: library.today, calendar: library.calendar)
                dayNumber = d.day
            }
        case .project(let id): (text, symbol, link) = (s.project(id)?.title ?? "", "circle", .project(id))
            tint = Palette.blue
        case .area(let id):
            let title = s.area(id)?.title ?? ""
            (text, symbol, link) = (title, areaSymbol(title), .area(id))
        case .later: text = section.title ?? ""
        }
    }
}

/// The line under Focus that stands for the rest of Today. Tapping it brings them out, or folds them away again.
struct RestRow: View {
    let rest: RestOfToday
    let model: ScreenModel
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        Button { if model.isEditing { model.close() } else { model.toggleRest() } } label: {
            let line = textSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 14))
            line {
                HStack(spacing: 14) {
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.metaIcon)
                        .rotationEffect(.degrees(rest.isOpen ? 90 : 0)).frame(width: 23)
                        .accessibilityHidden(true)
                    Text(rest.title).foregroundStyle(Palette.muted).contentTransition(.numericText())
                }
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                if !rest.isOpen {
                    FlowLayout(spacing: 14, lineSpacing: 4) {
                        if let text = rest.needMeText { Text(text).foregroundStyle(Palette.needsYou) }
                        ForEach(rest.deadlineTexts, id: \.self) { Text($0).foregroundStyle(Palette.due) }
                    }
                    .fontWeight(.semibold)
                    .transition(.opacity)
                }
            }
            .font(.subheadline)
            .padding(.vertical, textSize.isAccessibilitySize ? 10 : 0)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .padding(.horizontal, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(model.insertion?.isOnRest == true ? Palette.blue.opacity(0.16) : .clear))
        .overlay(alignment: .top) { Palette.separator.frame(height: 1).padding(.horizontal, 10) }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.restFrame = $0 }
        .onDisappear { model.restFrame = nil }
        .onChange(of: rest, initial: true) { model.deselectHidden() }
        .padding(.top, 8)
        .accessibilityValue(rest.isOpen ? "Expanded" : "Collapsed")
    }
}

struct SectionHeader: View {
    let title: SectionTitle
    let model: ScreenModel

    var body: some View {
        HStack(spacing: 8) {
            if let n = title.dayNumber { Text("\(n)").type(22, .bold).monospacedDigit() }
            if let symbol = title.symbol { Glyph(symbol, size: 17).foregroundStyle(title.tint) }
            Text(title.text).font(.body.bold())
                .foregroundStyle(title.dayNumber == nil ? Palette.ink : Palette.muted)
            if title.link != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.top, 16)
        .padding(.bottom, 6)
        .contentShape(Rectangle())
        .onTapGesture { if let link = title.link { model.go(to: link) } else { model.close() } }
        .accessibilityAddTraits(.isHeader)
    }
}

/// A project as a row in a list.
struct ProjectRow: View {
    let project: Project
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        let p = library.progress(of: project.id)
        Button { model.go(to: .project(project.id)) } label: {
            HStack(spacing: 14) {
                ProgressPie(done: p.done, total: p.total, lineWidth: 1.9).frame(width: 21, height: 21).frame(width: 23)
                Text(project.title.isEmpty ? "New Project" : project.title).fontWeight(.semibold).foregroundStyle(Palette.ink)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted)
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// A deleted project, area, folder or heading in the Trash, and its way back.
private struct TrashedListRow: View {
    let list: TrashedList
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        let (kind, symbol) = switch list.ref.type {
        case .area: ("Area", areaSymbol(list.title))
        case .folder: ("Folder", "folder")
        case .heading: ("Heading", "list.bullet")
        case .note: ("Note", "note.text")
        default: ("Project", "circle")
        }
        HStack(spacing: 14) {
            Glyph(symbol, size: 21).foregroundStyle(Palette.metaIcon).frame(width: 23)
            VStack(alignment: .leading, spacing: 2) {
                Text(list.title.isEmpty ? "New \(kind)" : list.title).foregroundStyle(Palette.ink).lineLimit(1)
                Text(kind).type(14).foregroundStyle(Palette.muted)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 8)
            Button("Put Back") { library.putBack([list.id], undo: model.undo) }
                .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
        }
        .padding(10)
    }
}

struct EmptyList: View {
    let list: ListID

    var body: some View {
        Glyph(list.symbol, size: 72)
            .foregroundStyle(Palette.metaIcon.opacity(0.5))
            .frame(maxWidth: .infinity)
            .padding(.top, 120)
            .accessibilityLabel("Nothing here")
    }
}

/// What can be done with the list as a whole.
private struct ListMenu: View {
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        Menu {
            Button("Select", systemImage: "checkmark.circle") { model.startSelecting() }
            if model.session.logMode != .immediately, model.session.list != .logbook, model.session.list != .trash {
                Button("Log Completed", systemImage: "book.closed") { ScreenModel.animated { model.session.logCompleted() } }
            }
            if model.session.list == .inbox || !NotePlace(model.session.list).isInbox {
                Button("New Note", systemImage: "square.and.pencil") { model.newNote() }
            }
            if !NotePlace(model.session.list).isInbox { Button("New Folder", systemImage: "folder.badge.plus") { model.newFolder() } }
            if case .project(let id) = model.session.list {
                Button("New Heading", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    _ = library.addHeading("New Heading", project: id, undo: model.undo)
                }
                Button("Complete Project", systemImage: "checkmark") {
                    model.completeProject(id)
                }
                Button("Delete Project", systemImage: "trash", role: .destructive) { model.askToDeleteList(RecordRef(.project, id)) }
            }
            if case .area(let id) = model.session.list {
                Button("New Project", systemImage: "circle") { model.newProject() }
                if let area = library.snapshot.area(id) { AreaBlogMenu(area: area, undo: model.undo) }
                Button("Delete Area", systemImage: "trash", role: .destructive) { model.askToDeleteList(RecordRef(.area, id)) }
            }
        } label: { GlassCircle(symbol: "ellipsis") }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
    }
}
