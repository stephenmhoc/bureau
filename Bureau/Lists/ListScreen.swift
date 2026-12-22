import BureauCore
import BureauKit
import SwiftUI

/// One list as Things shows it: a big title, its sections, rows that open in place as cards, and the add button over
/// the bottom corner.
struct ListScreen: View {
    @Bindable var model: ScreenModel
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var showsTitle = false
    @State private var width: CGFloat = 0
    @State private var tagFilter: String?

    var body: some View {
        let dated = library.addingDatedProjects(to: model.content, of: model.session.list)
        let content = dated.content
        ScrollViewReader { scroller in
            List {
                ListHeader(model: model)
                    .plainRow()
                if !content.projects.isEmpty {
                    ForEach(content.projects) { ProjectRow(project: $0, model: model).plainRow() }
                }
                ForEach(content.sections) { section in
                    if let title = SectionTitle(section, list: model.session.list, library: library) {
                        SectionHeader(title: title, model: model).plainRow()
                    }
                    ForEach(dated.projects[section.kind] ?? []) { ProjectRow(project: $0, model: model).plainRow() }
                    if isDraft(in: section, at: .start) { draftRow }
                    ForEach(section.todos) { todo in
                        TodoItem(todo: todo, model: model)
                        if isDraft(in: section, at: .after(todo.id)) { draftRow }
                    }
                    .dropDestination(for: TodoDrag.self) { items, index in
                        model.drop(items.flatMap(\.ids), into: section.kind, at: index)
                    }
                    if isDraft(in: section, at: .end) { draftRow }
                }
                if let d = model.draft, !content.sections.contains(where: { $0.kind == d.section }) { draftRow }
                if model.session.list == .today, !content.suggested.isEmpty {
                    SuggestionsTray(todos: content.suggested, model: model).plainRow()
                }
                if isEmpty(content), dated.projects.isEmpty {
                    EmptyList(list: model.session.list).plainRow()
                }
                // Tapping below the last row closes what's open.
                Color.clear.frame(height: 160).contentShape(Rectangle()).onTapGesture { model.close() }.plainRow()
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .environment(\.defaultMinListRowHeight, 1)
            .contentMargins(.horizontal, sizeClass == .regular ? max(24, (width - 680) / 2) : 0, for: .scrollContent)
            .scrollDismissesKeyboard(.interactively)
            .animation(Motion.rows(reduce: reduceMotion), value: ListLayoutKey(content))
            .onChange(of: model.draft == nil) { _, none in
                if !none { withAnimation { scroller.scrollTo(DraftCard.scrollID, anchor: .center) } }
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 48 } action: { _, new in showsTitle = new }
        .background(Palette.pane)
        .overlay(alignment: .bottom) { if model.isSelecting { SelectionBar(model: model) } }
        .overlay(alignment: .bottomTrailing) {
            if !model.isSelecting, !model.isEditing {
                AddButton(model: model).padding(.trailing, 22).padding(.bottom, 6)
            }
        }
        .overlay { InsertionLine(model: model) }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbar }
        .navigationBarBackButtonHidden(model.isSelecting)
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        let title = model.session.list.title(in: library.snapshot)
        ToolbarItem(placement: .principal) {
            Text(title).font(.headline).opacity(showsTitle ? 1 : 0).accessibilityHidden(!showsTitle)
        }
        if model.isSelecting {
            ToolbarItem(placement: .topBarLeading) { Button("Done") { model.stopSelecting() } }
            ToolbarItem(placement: .topBarTrailing) { Button("Select All") { model.selectAll() } }
        } else if model.isEditing {
            ToolbarItem(placement: .topBarTrailing) { Button("Done") { model.close() } }
        } else {
            if sizeClass == .regular {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Search", systemImage: "magnifyingglass") { model.isSearching = true }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { ListMenu(model: model) }
        }
    }

    private func isDraft(in section: ListSection, at spot: TodoDraft.Spot) -> Bool {
        guard let d = model.draft, d.section == section.kind else { return false }
        // The to-do it follows may have gone meanwhile.
        if spot == .end, case .after(let id) = d.spot { return !section.todos.contains { $0.id == id } }
        return d.spot == spot
    }

    private var draftRow: some View {
        DraftCard(model: model).id(DraftCard.scrollID).plainRow()
    }

    private func isEmpty(_ c: ListContent) -> Bool {
        model.draft == nil && c.projects.isEmpty && c.suggested.isEmpty && c.allTodos.isEmpty && model.session.list != .upcoming
    }
}

extension View {
    /// A list row with no separator or background of its own.
    func plainRow() -> some View {
        listRowSeparator(.hidden).listRowBackground(Color.clear).listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
    }
}

/// A to-do in the list: its row, or its open card.
private struct TodoItem: View {
    let todo: Todo
    let model: ScreenModel

    var body: some View {
        if model.openTodo == todo.id {
            TodoCard(todo: todo, model: model)
                .padding(.vertical, 8)
                .plainRow()
        } else {
            let payload = model.dragPayload(for: todo.id)
            TodoRow(todo: todo, model: model)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.rowFrames[todo.id] = $0 }
                .onDisappear { model.rowFrames[todo.id] = nil }
                .draggable(payload)
                .swipeActions(edge: .leading) {
                    Button("When", systemImage: "calendar") { model.edit(.when, [todo.id]) }.tint(Palette.star)
                }
                .swipeActions(edge: .trailing) {
                    Button("Select", systemImage: "checkmark.circle") { model.select(todo.id) }.tint(Palette.blue)
                }
                .contextMenu { TodoMenu(ids: model.selection.contains(todo.id) ? model.targets : [todo.id], model: model) }
                // Last: a list ignores row styling with these wrapped around it.
                .plainRow()
        }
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
            icon(list).frame(width: 30)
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
        .font(.largeTitle.bold())
        .foregroundStyle(Palette.ink)
        .padding(.leading, 8)
        .padding(.bottom, 10)
        .contentShape(Rectangle())
        .onTapGesture { model.close() }
        .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder private func icon(_ list: ListID) -> some View {
        if case .project(let id) = list {
            let p = library.progress(of: id)
            ProgressPie(done: p.done, total: p.total, lineWidth: 2.4).frame(width: 26, height: 26)
        } else if case .area(let id) = list {
            Image(systemName: areaSymbol(library.snapshot.area(id)?.title ?? "")).font(.title2).foregroundStyle(list.tint)
        } else {
            Image(systemName: list.titleSymbol).font(.title2).foregroundStyle(list.tint)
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
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let n = title.dayNumber { Text("\(n)").font(.title2.bold()).monospacedDigit() }
                if let symbol = title.symbol { Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(title.tint) }
                Text(title.text).font(.headline)
                    .foregroundStyle(title.dayNumber == nil ? Palette.ink : Palette.muted)
                if title.link != nil { Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Palette.muted) }
                Spacer(minLength: 0)
            }
            Rectangle().fill(Palette.separator).frame(height: 1)
        }
        .padding(.horizontal, 10)
        .padding(.top, 22)
        .padding(.bottom, 4)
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
                ProgressPie(done: p.done, total: p.total, lineWidth: 1.8).frame(width: 21, height: 21)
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
        Image(systemName: list.symbol)
            .font(.system(size: 64, weight: .thin))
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
        } label: { Label("More", systemImage: "ellipsis") }
    }
}
