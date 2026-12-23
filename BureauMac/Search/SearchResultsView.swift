import BureauCore
import BureauKit
import SwiftUI

/// Search results as the query is typed, grouped by the list each to-do lives in. Return or double-click opens one in
/// its list.
struct SearchResultsView: View {
    @Bindable var model: WindowModel
    @Environment(Library.self) private var library
    @State private var search = NoteSearch()

    var body: some View {
        let groups = SearchGroup.make(library.search(model.searchText), library: library)
        let notes = search.found
        GeometryReader { geo in
            let inset = TodoListView.leading - 8
            let trail = TodoListView.trailing(width: geo.size.width)
            List(selection: $model.selection) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 20, weight: .semibold)).foregroundStyle(Palette.muted)
                    Text("Results for “\(model.searchText)”").font(.system(size: 26, weight: .bold)).foregroundStyle(Palette.ink).lineLimit(1)
                }
                .background(TableHighlightOff())
                .padding(.top, 14).padding(.bottom, 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                .plainRow()

                if groups.isEmpty, notes.isEmpty, search.query == model.searchText.trimmingCharacters(in: .whitespaces) {
                    EmptySearch()
                        .frame(maxWidth: .infinity)
                        .padding(.top, 60)
                        .plainRow()
                }
                ForEach(groups) { group in
                    Label(group.title, systemImage: group.list.symbol)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 14).padding(.bottom, 2)
                    .listRowInsets(EdgeInsets(top: 0, leading: inset + 8, bottom: 0, trailing: trail))
                        .plainRow()
                    ForEach(group.todos) { t in
                        TodoRow(todo: t, list: group.rowList, model: model)
                            .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                            .listRowSeparator(.hidden)
                    }
                }
                if !notes.isEmpty {
                    Label("Notes", systemImage: "note.text")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .padding(.top, 14).padding(.bottom, 2)
                        .listRowInsets(EdgeInsets(top: 0, leading: inset + 8, bottom: 0, trailing: trail))
                        .plainRow()
                    ForEach(notes) { n in
                        NoteResultRow(found: n, selected: model.selection.contains(n.id))
                            .listRowInsets(EdgeInsets(top: 0, leading: inset, bottom: 0, trailing: trail))
                            .listRowSeparator(.hidden)
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .scrollEdgeEffectStyle(.soft, for: .top)
            .onCopyCommand { model.copyTodos(); return [] }
            .onDeleteCommand { model.delete() }
            .onExitCommand { model.searchText = "" }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if ids.count == 1, let id = ids.first { Button("Show in List") { show(id) } }
            } primaryAction: { ids in
                if let id = ids.first { show(id) }
            }
        }
        .modifier(RowPopoverHost(model: model))
        .task(id: [model.searchText, library.version]) { await search.update(model.searchText, library: library) }
    }

    private func show(_ id: UUID) { if library.snapshot.note(id) != nil { model.revealNote(id, finding: SearchWords(model.searchText)) } else { model.reveal(id) } }
}

private struct NoteResultRow: View {
    let found: FoundNote
    let selected: Bool
    @Environment(Library.self) private var library

    var body: some View {
        let note = found.note
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: note.kind == .journal ? "moon" : "note.text").font(.system(size: 13)).foregroundStyle(note.kind == .journal ? Palette.journal : Palette.note)
                .frame(width: 18, height: 20)
            VStack(alignment: .leading, spacing: 3) {
                Text(found.title.attributed).font(.system(size: 14)).foregroundStyle(Palette.ink).frame(minHeight: 20)
                Text(found.excerpt.attributed).font(.system(size: 12)).foregroundStyle(Palette.muted).lineLimit(2)
                let place = library.snapshot.place(of: note)
                if place != nil || !note.tags.isEmpty {
                    HStack(spacing: 8) {
                        if let place { Label(place.name, systemImage: place.symbol).labelStyle(.tightIcon) }
                        ForEach(note.tags, id: \.self) { TagChip(tag: $0) }
                    }
                    .font(.system(size: 11)).foregroundStyle(Palette.muted)
                }
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .padding(.vertical, 7)
        .padding(.horizontal, 8)
        .modifier(RowHighlight(selected: selected))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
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

/// Results for one list.
struct SearchGroup: Identifiable {
    var list: ListID
    var title: String
    var todos: [Todo]
    var id: ListID { list }
    /// The list its rows look like they're in. Upcoming's rows leave out the date, which its headers have there.
    var rowList: ListID { list == .upcoming ? .anytime : list }

    /// Groups results by where each to-do lives, in sidebar order, with the Logbook last.
    static func make(_ results: [Todo], library: Library) -> [SearchGroup] {
        let s = library.snapshot
        let today = library.today
        func home(_ t: Todo) -> ListID {
            if t.isDone { return .logbook }
            if let p = s.project(s.projectID(of: t)) { return .project(p.id) }
            if let a = s.area(t.area) { return .area(a.id) }
            if let w = t.when { return w <= today ? .today : .upcoming }
            if t.isSomeday { return .someday }
            return t.inInbox ? .inbox : .anytime
        }
        var order: [ListID] = [.inbox, .today, .upcoming, .anytime, .someday]
        order += s.projects.filter { $0.area == nil }.map { .project($0.id) }
        for a in s.areas {
            order.append(.area(a.id))
            order += s.projects.filter { $0.area == a.id }.map { .project($0.id) }
        }
        order.append(.logbook)
        let byHome = Dictionary(grouping: results.filter { $0.state != .dismissed && $0.state != .suggested }, by: home)
        return order.compactMap { id in
            guard let todos = byHome[id], !todos.isEmpty else { return nil }
            return SearchGroup(list: id, title: id.title(in: s), todos: todos)
        }
    }
}
