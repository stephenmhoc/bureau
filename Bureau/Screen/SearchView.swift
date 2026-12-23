import BureauKit
import SwiftUI

/// Quick Find: lists and projects by name, to-dos and notes by any of their words.
struct SearchView: View {
    let model: ScreenModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var searching = true
    @State private var search = NoteSearch()

    var body: some View {
        let library = model.library, q = query.trimmingCharacters(in: .whitespaces)
        let s = library.snapshot
        let lists = (ListID.builtIn + ListID.goToOnly + ListID.noteLists(in: s) + s.areas.map { .area($0.id) } + s.projects.filter(\.isOpen).map { .project($0.id) })
            .filter { q.isEmpty ? ListID.builtIn.contains($0) || ListID.goToOnly.contains($0) || $0.isNotes : $0.title(in: s).localizedCaseInsensitiveContains(q) }
        NavigationStack {
            List {
                Section {
                    ForEach(lists, id: \.self) { list in
                        Button { model.go(to: list) } label: {
                            Label { Text(list.title(in: s)).foregroundStyle(Palette.ink) } icon: { Image(systemName: list.symbol).foregroundStyle(list.tint) }
                        }
                    }
                }
                if !q.isEmpty {
                    if !search.found.isEmpty {
                        Section("Notes") {
                            ForEach(search.found) { n in Button { model.reveal(note: n.id, finding: SearchWords(q)) } label: { NoteRow(note: n.note, found: n) } }
                        }
                    }
                    Section("To-Dos") {
                        ForEach(library.search(q)) { t in
                            Button { model.isSearching = false; model.reveal(t.id) } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(t.title).foregroundStyle(t.isDone ? Palette.muted : Palette.ink)
                                    TodoMeta(todo: t, list: .inbox)
                                }
                            }
                        }
                    }
                }
            }
            #if DEBUG
            .onAppear { if query.isEmpty { query = SampleLaunchOptions.query } }
            #endif
            .task(id: q.isEmpty ? [] : [q, library.version]) { await search.update(q, library: library) }
            .searchable(text: $query, isPresented: $searching, prompt: "Quick Find")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } } }
            .navigationTitle("Search").navigationBarTitleDisplayMode(.inline)
        }
        .environment(library)
    }
}
