import BureauCore
import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// One list, as in the mockups: a big title, its sections, rows that open in place as cards, and the add button over
/// the bottom corner. It's a stack in a scroll view rather than a `List`, whose rows can't grow, part or follow a
/// finger the way these do.
struct ListScreen: View {
    @Bindable var model: ScreenModel
    /// Whether this is a screen of its own, on an iPhone or in a small window.
    let fillsWindow: Bool
    /// Whether there's a sidebar to open from here.
    var hidesSidebar = false
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsTitle = false
    /// What it takes, over the safe area, to float things 34pt from the screen's bottom.
    @State private var bottomGap: CGFloat = 0
    @State private var keyboard = KeyboardWatcher()
    @Namespace private var glass

    var body: some View {
        let dated = library.addingDatedProjects(to: model.content, of: model.session.list)
        let content = dated.content
        ScrollViewReader { scroller in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ListHeader(model: model).modifier(Dimmed(model: model, isOn: fillsWindow))
                    ForEach(content.projects) { ProjectRow(project: $0, model: model).modifier(Dimmed(model: model, isOn: fillsWindow)) }
                    ForEach(content.sections) { section in
                        if let title = SectionTitle(section, list: model.session.list, library: library) {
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
                    }
                    if let d = model.draft, !content.sections.contains(where: { $0.kind == d.section }) { DraftItem(model: model) }
                    if model.session.list == .today, !content.suggested.isEmpty {
                        SuggestionsTray(todos: content.suggested, model: model).modifier(Dimmed(model: model, isOn: fillsWindow))
                    }
                    if isEmpty(content), dated.projects.isEmpty { EmptyList(list: model.session.list).transition(.opacity) }
                }
                .animation(Motion.rows(reduce: reduceMotion), value: ListLayoutKey(content))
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
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 40 } action: { _, new in
                withAnimation(.smooth(duration: 0.2)) { showsTitle = new }
            }
            // The keyboard coming up mustn't cover the card being typed in.
            .onScrollGeometryChange(for: CGFloat.self) { $0.containerSize.height - $0.contentInsets.bottom } action: { old, new in
                guard new < old else { return }
                withAnimation(Motion.card(reduce: reduceMotion)) {
                    if model.draft != nil { scroller.scrollTo(DraftCard.scrollID) } else if let id = model.openTodo { scroller.scrollTo(id) }
                }
            }
            // Only as far as it takes.
            .onChange(of: model.draft == nil) { _, none in
                if !none { withAnimation(Motion.card(reduce: reduceMotion)) { scroller.scrollTo(DraftCard.scrollID) } }
            }
            .onChange(of: model.openTodo) { _, id in
                // Only as far as it takes to have the whole card in view.
                if let id { withAnimation(Motion.card(reduce: reduceMotion)) { scroller.scrollTo(id) } }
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
            let shows = !model.isSelecting && model.draft == nil && !(fillsWindow && model.openTodo != nil)
            AddButton(model: model)
                .scaleEffect(shows ? 1 : 0.3)
                .opacity(shows ? 1 : 0)
                // The new to-do's card takes over from it at once; it pops back when that's done.
                .animation(shows ? Motion.release(reduce: reduceMotion) : nil, value: shows)
                .allowsHitTesting(shows)
                .accessibilityHidden(!shows)
                .padding(.trailing, 26).padding(.bottom, bottomGap)
        }
        .toolbarVisibility(.hidden, for: .navigationBar)
        .background { SwipeBackEnabler() }
        .sensoryFeedback(.selection, trigger: model.selection.count)
        .sensoryFeedback(.selection, trigger: model.insertion?.spot)
    }

    // MARK: Bars

    /// The glass buttons at the top (.bar). They melt into each other as what they're for changes.
    private var bar: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                if model.isSelecting {
                    GlassPill { model.stopSelecting() } label: { Text("Done") }.glassEffectID("leading", in: glass)
                } else if fillsWindow {
                    Button { model.shown = nil } label: {
                        HStack(spacing: 4) { Glyph("chevron.left", size: 20); Text("Lists") }
                            .font(.body).foregroundStyle(Palette.ink)
                            .padding(.leading, 10).padding(.trailing, 16).frame(height: 46).contentShape(.capsule)
                            .modifier(MockupGlass(shape: .capsule))
                    }
                    .buttonStyle(.plain).glassEffectID("leading", in: glass)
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
            Text(model.session.list.title(in: library.snapshot)).font(.headline).foregroundStyle(Palette.ink)
                .opacity(showsTitle ? 1 : 0).offset(y: showsTitle ? 0 : 8).blur(radius: showsTitle ? 0 : 4)
                .accessibilityHidden(true).allowsHitTesting(false)
        }
        .padding(.horizontal, fillsWindow ? 16 : 18)
        .offset(y: fillsWindow ? -4 : 3)
        .frame(height: fillsWindow ? 50 : 56, alignment: .top)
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
    @State private var position = ScrollPosition()
    @State private var scroll = Box()

    /// Scrolling changes these many times a second, and nothing needs drawing again for it.
    private final class Box { var offset: CGFloat = 0, end: CGFloat = 0 }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: [CGFloat].self) {
                [$0.contentOffset.y, max(0, $0.contentSize.height + $0.contentInsets.bottom - $0.containerSize.height)]
            } action: { _, new in (scroll.offset, scroll.end) = (new[0], new[1]) }
            .task(id: direction) {
                while direction != 0, !Task.isCancelled {
                    let y = scroll.offset + CGFloat(direction) * 7
                    if direction > 0, y > scroll.end { return }
                    position.scrollTo(y: max(-60, y))
                    try? await Task.sleep(for: .milliseconds(16))
                }
            }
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
        let place = model.insertion
        model.dragEnded()
        guard let place, let index = model.index(of: place) else { return false }
        let providers = info.itemProviders(for: [.bureauTodos])
        let here = model.content.allTodos.map(\.id).filter(model.lifted.contains)
        if here.count == providers.count {
            model.drop(here, into: place.section, at: index)
        } else {
            // From another window: all of them together, in the order they were picked up.
            Task {
                let ids = await providers.todoIDs()
                if !ids.isEmpty { model.drop(ids, into: place.section, at: index) }
            }
        }
        return true
    }
}

/// The list's icon and name, and a project's or area's editable title.
struct ListHeader: View {
    let model: ScreenModel
    @Environment(Library.self) private var library
    @State private var title = ""
    @FocusState private var focused: Bool

    private var record: RecordRef? {
        switch model.session.list {
        case .project(let id): RecordRef(.project, id)
        case .area(let id): RecordRef(.area, id)
        default: nil
        }
    }

    var body: some View {
        let list = model.session.list
        HStack(spacing: 12) {
            icon(list).frame(minWidth: 30, minHeight: 30)
            if let record {
                TextField(record.type == .project ? "New Project" : "New Area", text: $title)
                    .focused($focused)
                    .submitLabel(.done)
                    .onChange(of: focused) { _, on in if !on { save(record) } }
                    .onAppear {
                        title = list.title(in: library.snapshot)
                        if model.renaming == record { model.renaming = nil; focused = true }
                    }
                    .onChange(of: list.title(in: library.snapshot)) { _, new in if !focused { title = new } }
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
                .animation(.spring(duration: 0.6, bounce: 0.2), value: p.done)
        } else if case .area(let id) = list {
            Glyph(areaSymbol(library.snapshot.area(id)?.title ?? ""), size: 30).foregroundStyle(list.tint)
        } else {
            Glyph(list.titleSymbol, size: 30).foregroundStyle(list.tint)
        }
    }

    private func save(_ record: RecordRef) {
        let new = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if new != model.session.list.title(in: library.snapshot) { library.rename(record, new, undo: model.undo) }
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
        case .plain: return nil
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

private struct EmptyList: View {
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
            if case .project(let id) = model.session.list {
                Button("New Heading", systemImage: "text.line.first.and.arrowtriangle.forward") {
                    _ = library.addHeading("New Heading", project: id, undo: model.undo)
                }
                Button("Complete Project", systemImage: "checkmark") {
                    if !model.session.completeProject(id) { model.completingProject = id }
                }
                Button("Delete Project", systemImage: "trash", role: .destructive) { model.session.deleteList(RecordRef(.project, id)) }
            }
            if case .area(let id) = model.session.list {
                Button("Delete Area", systemImage: "trash", role: .destructive) { model.session.deleteList(RecordRef(.area, id)) }
            }
        } label: { GlassCircle(symbol: "ellipsis") }
            .buttonStyle(.plain)
            .accessibilityLabel("More")
    }
}
