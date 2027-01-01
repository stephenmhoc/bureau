import BureauCore
import BureauKit
import SwiftUI

/// Search results as the query is typed, to-dos and notes of every kind together, best first, with the chosen one beside them
/// when there's room. Return or double-click shows it where it lives.
struct SearchResultsView: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.openWindow) private var openWindow
    @Environment(\.appearsActive) private var appearsActive
    @State private var search = LibrarySearch()
    @FocusState private var focused: Bool

    private static let column: CGFloat = 320, roomForBoth: CGFloat = 700

    var body: some View {
        // The kind chosen may have none of what's being looked for now.
        let results = search.results, scope = results.count(model.searchScope) > 0 ? model.searchScope : .all, hits = results.hits(in: scope)
        GeometryReader { geo in
            let isWide = geo.size.width >= Self.roomForBoth
            VStack(alignment: .leading, spacing: 0) {
                SearchScopeBar(results: results, scope: scope) { model.searchScope = $0 }
                    .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 10)
                HStack(spacing: 0) {
                    list(hits).frame(width: isWide ? Self.column : nil).frame(maxWidth: isWide ? nil : .infinity)
                    if isWide {
                        Rectangle().fill(Palette.separator).frame(width: 1)
                        reader(hits).frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
            .onChange(of: isWide, initial: true) { _, wide in
                model.showsFound = wide
                model.followFound()
            }
        }
        .onChange(of: model.selection) { model.followFound() }
        .onChange(of: hits.map(\.id)) { _, ids in
            let kept = model.selection.intersection(ids)
            model.foundOrder = ids
            if kept != model.selection { model.selection = kept }
        }
        .onChange(of: [model.searchText, model.searchScope.rawValue]) { if model.selection.isEmpty { model.followFound() } }
        .onChange(of: search.query) { model.findAgain() }
        .onChange(of: library.version) { model.leaveFoundIfGone() }
        .task(id: [model.searchText, library.version]) { await search.update(model.searchText, library: library) }
    }

    private func list(_ hits: [SearchHit]) -> some View {
        ScrollViewReader { proxy in
            List(selection: $model.selection) {
                if hits.isEmpty, search.query == model.searchText.trimmingCharacters(in: .whitespaces) {
                    EmptySearch().frame(maxWidth: .infinity).padding(.top, 60).background(TableHighlightOff()).plainRow()
                }
                ForEach(hits) { hit in
                    SearchHitRow(hit: hit, model: model, selected: model.selection.contains(hit.id), strong: focused && appearsActive)
                        .background(TableHighlightOff())
                        .listRowInsets(EdgeInsets(top: 1, leading: 8, bottom: 1, trailing: 8))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .environment(\.defaultMinListRowHeight, 1)
            .focused($focused)
            .onCopyCommand {
                if model.noteTargets.isEmpty { model.copyTodos() } else { model.copyNotes() }
                return []
            }
            .onDeleteCommand { if model.noteTargets.isEmpty { model.delete() } else { model.deleteNotes(model.noteTargets) } }
            .onExitCommand { model.searchText = "" }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if ids.count == 1, let id = ids.first {
                    Button("Show in List") { show(id) }
                    if library.snapshot.note(id) != nil { Button("Open in New Window") { openWindow(id: NoteWindow.sceneID, value: id) } }
                }
            } primaryAction: { ids in
                if let id = ids.first { show(id) }
            }
            .modifier(RowPopoverHost(model: model))
            .onChange(of: model.selection) { _, new in if new.count == 1, let id = new.first { proxy.scrollTo(id) } }
            .onChange(of: model.listFocusRequest) { focused = true }
        }
    }

    @ViewBuilder private func reader(_ hits: [SearchHit]) -> some View {
        if let editor = model.foundEditor {
            // A journal entry is dark in here, and the rest of the window isn't.
            NotePane(editor: editor, showsHistory: $model.showsNoteHistory).environment(\.colorScheme, editor.isNight ? .dark : colorScheme).id(ObjectIdentifier(editor))
        } else if model.selection.count == 1, let id = model.selection.first, let todo = library.snapshot.todo(id) {
            FoundTodoView(todo: todo, model: model)
        } else {
            Text(model.selection.count > 1 ? "\(model.selection.count) selected" : "").font(.system(size: 15)).foregroundStyle(.tertiary)
        }
    }

    @Environment(\.colorScheme) private var colorScheme

    private func show(_ id: UUID) { if library.snapshot.note(id) != nil { model.revealNote(id, finding: SearchWords(model.searchText)) } else { model.reveal(id) } }
}

/// The kinds found, with how many there are of each.
private struct SearchScopeBar: View {
    let results: SearchResults
    let scope: SearchScope
    let choose: (SearchScope) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(results.scopes, id: \.self) { s in
                    let isChosen = s == scope
                    Button { choose(s) } label: {
                        HStack(spacing: 5) {
                            Text(s.title).fontWeight(.medium)
                            Text(results.count(s), format: .number).monospacedDigit().opacity(0.65)
                        }
                        .font(.system(size: 12))
                        .foregroundStyle(isChosen ? Palette.pane : Palette.ink)
                        .padding(.horizontal, 12).frame(height: 26)
                        .background(Capsule().fill(isChosen ? Palette.ink : Palette.pill))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isChosen ? .isSelected : [])
                }
            }
        }
        .scrollIndicators(.never)
        .frame(height: 26)
    }
}

/// One result: what it's called, what kind it is, and the words that were found.
private struct SearchHitRow: View {
    let hit: SearchHit
    let model: WindowModel
    let selected: Bool
    /// Selected in the list that has the keyboard.
    let strong: Bool
    @Environment(Library.self) private var library

    var body: some View {
        let lit = selected && strong, quiet = lit ? Color.white.opacity(0.85) : Palette.muted
        HStack(alignment: .top, spacing: 9) {
            symbol(lit).frame(width: 16, height: 17)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(hit.title.text.isEmpty ? AttributedString(hit.scope == .todos ? "New To-Do" : "New Note") : words(hit.title, lit)).font(.system(size: 13, weight: .semibold)).foregroundStyle(lit ? .white : Palette.ink)
                        .lineLimit(2).frame(maxWidth: .infinity, alignment: .leading)
                    Text(hit.scope.one).font(.system(size: 11)).foregroundStyle(quiet).fixedSize()
                }
                if let excerpt = hit.excerpt, !excerpt.text.isEmpty { Text(words(excerpt, lit)).font(.system(size: 12)).foregroundStyle(quiet).lineLimit(2) }
                if let place { Label(place.title, systemImage: place.symbol).labelStyle(.tightIcon(lit ? .white : Palette.metaIcon)).font(.system(size: 11)).foregroundStyle(quiet) }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? (strong ? Palette.blue : Palette.pill) : .clear))
        .contentShape(Rectangle())
        .background(ViewProbe { [model, id = hit.id] in model.rowViews[id] = WeakView($0) })
        .accessibilityElement(children: .combine)
        .accessibilityValue(todo?.state == .completed ? "Completed" : todo?.state == .canceled ? "Canceled" : "")
        .accessibilityActions { if let todo { Button(todo.isDone ? "Mark as Open" : "Complete") { toggle(todo) } } }
    }

    private var todo: Todo? { if case .todo(let t) = hit { t.todo } else { nil } }
    private func toggle(_ t: Todo) { library.toggleDone(t.id, undo: model.undo) }

    @ViewBuilder private func symbol(_ lit: Bool) -> some View {
        switch hit {
        case .todo(let t): TodoCheckbox(state: t.todo.state, size: 14) { toggle(t.todo) }.accessibilityHidden(true)   // the row says it and does it
        case .note(let n):
            Image(systemName: n.note.kind == .journal ? "moon" : n.note.kind == .handwritten ? "pencil" : "note.text").font(.system(size: 12.5))
                .foregroundStyle(lit ? .white : n.note.kind == .journal ? Palette.evening : Palette.note)
        }
    }

    /// The list a to-do is in, the page a handwritten note is, or the project or area of another.
    private var place: (title: String, symbol: String)? {
        switch hit {
        case .todo(let t):
            let home = SearchGroup.home(of: t.todo, library: library)
            return (home.title(in: library.snapshot), home.symbol)
        case .note(let n):
            if n.note.page != nil, let scan = n.note.scan { return hit.excerpt?.text == scan.place ? nil : (scan.place, "doc") }
            return library.snapshot.place(of: n.note).map { ($0.name, $0.symbol) }
        }
    }

    /// What was looked for stands out on the selection's blue too, where yellow wouldn't.
    private func words(_ text: MarkedText, _ lit: Bool) -> AttributedString {
        guard lit else { return text.attributed }
        return text.pieces.reduce(into: AttributedString()) { out, piece in
            var words = AttributedString(piece.text)
            if piece.isMatch { words.backgroundColor = .white.opacity(0.28) }
            out += words
        }
    }
}

/// A to-do that was found, to read. It's written in where it lives.
private struct FoundTodoView: View {
    let todo: Todo
    let model: WindowModel
    @Environment(Library.self) private var library

    var body: some View {
        let home = SearchGroup.home(of: todo, library: library)
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Label(home.title(in: library.snapshot), systemImage: home.symbol).labelStyle(.tightIcon).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    TodoCheckbox(state: todo.state, size: 18) { library.toggleDone(todo.id, undo: model.undo) }.alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                    TodoMarks(todo: todo)
                    Text(todo.title.isEmpty ? "New To-Do" : todo.title).font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.ink).textSelection(.enabled)
                }
                VStack(alignment: .leading, spacing: 12) {
                    // As it's written: what agents write isn't made into anything here.
                    if !todo.notes.isEmpty { Text(verbatim: todo.notes).font(.system(size: 14)).foregroundStyle(Palette.ink).textSelection(.enabled) }
                    if !todo.checklist.isEmpty {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(todo.checklist) { item in
                                Label { Text(verbatim: item.title).foregroundStyle(item.done ? Palette.muted : Palette.ink) } icon: {
                                    Image(systemName: item.done ? "checkmark" : "circle").font(.system(size: 10, weight: .semibold)).foregroundStyle(Palette.blue)
                                }
                            }
                        }
                        .font(.system(size: 13))
                    }
                    TodoMeta(todo: todo, list: .anytime, showsContext: false) { model.openResult(of: todo) }
                    if let worker = todo.worker, let work = todo.work { AgentBadge(name: worker, label: AgentWords.label(todo, work, worker)) }
                    TodoMaker(todo: todo)
                    Button("Show in List") { model.reveal(todo.id) }
                }
                .padding(.leading, 28)
            }
            .frame(maxWidth: 560, alignment: .leading)
            .padding(.horizontal, 32).padding(.top, 14).padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct EmptySearch: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "magnifyingglass").font(.system(size: 40, weight: .light)).foregroundStyle(.quaternary)
            Text("Nothing matches.").font(.callout).foregroundStyle(.tertiary)
        }
    }
}

/// Results for one list, as they're printed.
struct SearchGroup: Identifiable {
    var list: ListID
    var title: String
    var todos: [Todo]
    var id: ListID { list }

    /// The list a to-do lives in.
    static func home(of t: Todo, library: Library) -> ListID {
        let s = library.snapshot
        if t.isDone { return .logbook }
        if let p = s.project(s.projectID(of: t)) { return .project(p.id) }
        if let a = s.area(t.area) { return .area(a.id) }
        return .inbox
    }

    /// Groups results by where each to-do lives, in sidebar order, with the Logbook last.
    static func make(_ results: [Todo], library: Library) -> [SearchGroup] {
        let s = library.snapshot
        var order: [ListID] = [.inbox]
        order += s.projects.filter { $0.area == nil }.map { .project($0.id) }
        for a in s.areas {
            order.append(.area(a.id))
            order += s.projects.filter { $0.area == a.id }.map { .project($0.id) }
        }
        order.append(.logbook)
        let byHome = Dictionary(grouping: results.filter { $0.state != .dismissed && $0.state != .suggested }) { home(of: $0, library: library) }
        return order.compactMap { id in
            guard let todos = byHome[id], !todos.isEmpty else { return nil }
            return SearchGroup(list: id, title: id.title(in: s), todos: todos)
        }
    }
}
