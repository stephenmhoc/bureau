import BureauCore
import BureauKit
import SwiftUI

/// Settings: where things go when nothing says otherwise. Synced, so it's the same on every device.
struct FilingSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let library = app.library, library.hasEverything, !library.snapshot.areas.isEmpty {
            Section {
                Picker("To-dos with a date go to", selection: Binding { library.chosenDefaultArea } set: { library.setDefaultArea($0) }) {
                    Text(library.firstArea.map { "First Area (\($0.title))" } ?? "First Area").tag(UUID?.none)
                    Divider()
                    areas(in: library)
                }
                Picker("Handwritten pages go to", selection: Binding { library.handwrittenArea } set: { library.setHandwrittenArea($0) }) {
                    Text("Inbox").tag(UUID?.none)
                    Divider()
                    areas(in: library)
                }
            } header: {
                Text("Filing")
            } footer: {
                Text("A to-do in the Inbox moves to this area once you give it a date. One already in an area or project stays there.")
            }
        }
    }

    private func areas(in library: Library) -> some View {
        ForEach(library.snapshot.areas) { a in Text(a.title.isEmpty ? "New Area" : a.title).tag(UUID?.some(a.id)) }
    }
}

/// Which of this device's blogs an area's posts go to. Only the blog's address is kept with the area, never its key.
struct AreaBlogMenu: View {
    let area: Area
    let undo: UndoManager?
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library

    var body: some View {
        let sites = app.publishing.sites
        if !sites.isEmpty || area.blog != nil {
            Picker("Posts Go to", selection: Binding { area.blog } set: { library.setBlog($0, of: area.id, undo: undo) }) {
                Text("Ask Each Time").tag(String?.none)
                Divider()
                ForEach(sites) { Text($0.name).tag(String?.some($0.id)) }
                // Added on another device, not this one.
                if let id = area.blog, !sites.contains(where: { $0.id == id }) { Text(Library.blogAddress(id)).tag(String?.some(id)) }
            }
            .pickerStyle(.menu)
        }
    }
}

/// Puts notes in their area's blog, or takes them out. Nothing for one in no area, and one that's published stays.
struct BlogMarkButton: View {
    let notes: [Note]
    let library: Library
    let undo: UndoManager?

    var body: some View {
        let s = library.snapshot, mine = notes.filter { s.areaID(of: $0) != nil }
        if !mine.isEmpty, mine.count == notes.count, mine.contains(where: { $0.published.isEmpty }) {
            let areMarked = mine.allSatisfy(\.isPost)
            Button(areMarked ? "Remove From Blog" : "Add to Blog", systemImage: "newspaper") { library.setPost(mine.map(\.id), !areMarked, undo: undo) }
        }
    }
}
