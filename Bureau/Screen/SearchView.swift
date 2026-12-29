import BureauKit
import SwiftUI

/// Quick Find: lists and projects by name, then to-dos, notes, handwritten pages and the journal by any of their words, best first.
struct SearchView: View {
    let model: ScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searching = true
    @State private var search = LibrarySearch()
    @State private var chosen = SearchScope.all

    var body: some View {
        let library = model.library, q = query.trimmingCharacters(in: .whitespaces)
        let s = library.snapshot, found = search.results
        // The kind chosen may have nothing for the next words.
        let scope = found.count(chosen) > 0 ? chosen : .all
        let lists = (ListID.builtIn + ListID.goToOnly + ListID.noteLists(in: s) + s.areas.map { .area($0.id) } + s.folders.map { .folder($0.id) } + s.projects.filter(\.isOpen).map { .project($0.id) })
            .filter { $0.exists(in: library) }
            .filter { q.isEmpty ? ListID.builtIn.contains($0) || ListID.goToOnly.contains($0) || $0.isNotes && NotePlace($0).isInbox : $0.title(in: s).localizedCaseInsensitiveContains(q) }
        NavigationStack {
            List {
                Section {
                    ForEach(lists, id: \.self) { list in
                        Button { model.go(to: list) } label: {
                            Label { Text(list.title(in: s)).foregroundStyle(Palette.ink) } icon: { Image(systemName: list.symbol).foregroundStyle(list.tint) }
                        }
                    }
                }
                if !q.isEmpty, !found.hits.isEmpty {
                    Section {
                        ForEach(found.hits(in: scope)) { row($0, q, showsKind: scope == .all) }
                    } header: {
                        if found.scopes.count > 2 { scopes(found, scope) }
                    }
                }
            }
            #if DEBUG
            .onAppear { if query.isEmpty { query = SampleLaunchOptions.query } }
            #endif
            .onChange(of: q.isEmpty) { chosen = .all }
            .task(id: q.isEmpty ? [] : [q, library.version]) { await search.update(q, library: library) }
            .searchable(text: $query, isPresented: $searching, prompt: "Quick Find")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        }
        .environment(library)
    }

    private func scopes(_ found: SearchResults, _ scope: SearchScope) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 8) {
                ForEach(found.scopes, id: \.self) { kind in
                    Button { chosen = kind } label: {
                        Text("\(kind.title) \(found.count(kind))").type(15, .medium).monospacedDigit().foregroundStyle(kind == scope ? .white : Palette.muted)
                            .padding(.horizontal, 14).padding(.vertical, 6)
                            .background(Capsule().fill(kind == scope ? Palette.metaIcon : Palette.pill))
                            .contentShape(Capsule().inset(by: -4))
                    }
                    .buttonStyle(ChipStyle())
                    .accessibilityAddTraits(kind == scope ? .isSelected : [])
                }
            }
            .padding(.horizontal, 20)
        }
        .scrollIndicators(.never)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 10, trailing: 0))
        .textCase(nil)
    }

    private func row(_ hit: SearchHit, _ q: String, showsKind: Bool) -> some View {
        Button {
            switch hit {
            case .note(let n): model.reveal(note: n.id, finding: SearchWords(q))
            case .todo(let t):
                model.isSearching = false
                model.reveal(t.todo.id)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                // Which kind each is, when they're all together.
                if showsKind { Text(hit.scope.one).type(13, .medium).foregroundStyle(Palette.muted) }
                switch hit {
                case .note(let n): NoteRow(note: n.note, found: n)
                case .todo(let t):
                    VStack(alignment: .leading, spacing: 3) {
                        Text(t.title.attributed).foregroundStyle(t.todo.isDone ? Palette.muted : Palette.ink)
                        if let words = t.excerpt { Text(words.attributed).type(15).foregroundStyle(Palette.muted).lineLimit(2) }
                        TodoMeta(todo: t.todo, list: .inbox)
                    }
                }
            }
        }
    }
}
