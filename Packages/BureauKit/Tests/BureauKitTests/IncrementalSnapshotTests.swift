import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// A library brings in only the records that changed. What it shows must be exactly what reading everything gives, after any run of
/// changes made here and brought by sync.
@MainActor
struct IncrementalSnapshotTests {
    @Test(arguments: 1...12) func whatItShowsIsWhatAFullReadGives(seed: UInt64) async throws {
        var random = SeededGenerator(seed)
        let server = try ServerStore()
        let devices = [try SyncDevice("mac", server: server), try SyncDevice("phone", server: server)]
        // The second as a widget or extension opens it: without to-dos done long ago, nor notes.
        let recent = Date().addingTimeInterval(-3600)
        let libraries = devices.map { Library(store: $0.store) }, partial = Library(store: devices[0].store, doneSince: recent)
        let undos = devices.map { _ in UndoManager() }

        func check(_ step: String) {
            for (d, l) in zip(devices + [devices[0]], libraries + [partial]) {
                l.reload()
                let whole = Library(store: d.store, doneSince: l === partial ? recent : nil).snapshot, shown = l.snapshot
                #expect(shown == whole, "\(step) with seed \(seed)")
                // Row by row, since what's cached for lists isn't part of being equal.
                #expect(shown.notes.map(\.displayTitle) == whole.notes.map(\.displayTitle) && shown.notes.map(\.preview) == whole.notes.map(\.preview))
            }
        }

        for n in 0..<140 {
            let i = Int.random(in: 0...1, using: &random), l = libraries[i], undo = undos[i]
            let step = change(l, undo, &random)
            if n % 3 == 0 { check(step) }
            if n % 11 == 0 {
                for d in devices.shuffled(using: &random) { await d.engine.syncNow() }
                check("sync")
            }
        }
        for d in devices + devices { await d.engine.syncNow() }
        check("the last sync")
        #expect(libraries[0].snapshot == libraries[1].snapshot)
    }

    /// One change such as the apps make. Returns what it was.
    private func change(_ l: Library, _ undo: UndoManager, _ random: inout SeededGenerator) -> String {
        let s = l.snapshot, words = ["Milk", "# Plan", "**Bold** words", "- [ ] item", "", "日本"]
        let word = words.randomElement(using: &random)!
        let areas = s.areas.map(\.ref), projects = s.projects.map(\.ref), headings = s.headings.map(\.ref)
        let folders = s.folders.map(\.ref)
        let all = areas + projects + folders + headings + s.todos.map(\.ref) + s.notes.map(\.ref)
        switch Int.random(in: 0..<23, using: &random) {
        case 0: l.addArea("Area \(word)", undo: undo); return "add area"
        case 1: l.addProject("Project \(word)", area: areas.randomElement(using: &random)?.id, undo: undo); return "add project"
        case 2:
            guard let p = projects.randomElement(using: &random) else { return "nothing" }
            l.addHeading("Heading", project: p.id, undo: undo)
            return "add heading"
        case 3, 4: l.addTodo("To-do \(word)", at: .inbox, undo: undo); return "add to-do"
        case 5: l.addNote(word, body: "\(word)\nmore\n", in: NotePlace(project: projects.randomElement(using: &random)?.id), undo: undo); return "add note"
        case 6, 7:
            guard let n = s.notes.randomElement(using: &random), let open = l.noteSession(n.id) else { return "nothing" }
            open.edit(text: n.body + word + "\n")
            if Bool.random(using: &random) { open.edit(title: word) }
            open.save()
            return "write in a note"
        case 8:
            guard let t = s.todos.randomElement(using: &random) else { return "nothing" }
            l.toggleDone(t.id, undo: undo)
            return "toggle"
        case 9:
            guard let t = s.todos.randomElement(using: &random) else { return "nothing" }
            l.set(t.ref, ["project": projects.randomElement(using: &random).map { .ref($0.id) } ?? .null, "heading": headings.randomElement(using: &random).map { .ref($0.id) } ?? .null], undo: undo)
            return "move a to-do"
        case 10:
            guard let n = s.notes.randomElement(using: &random) else { return "nothing" }
            l.set(n.ref, ["area": areas.randomElement(using: &random).map { .ref($0.id) } ?? .null, "pinned": .bool(Bool.random(using: &random))], undo: undo)
            return "move a note"
        case 11, 12:
            guard let r = all.randomElement(using: &random) else { return "nothing" }
            l.delete(r, undo: undo)
            return "delete a \(r.type)"
        case 13:
            let gone = [RecordType.todo, .note, .project, .folder, .heading, .area].flatMap { l.trashedStates($0) }
            guard let r = gone.randomElement(using: &random)?.ref else { return "nothing" }
            l.putBack([r.id], undo: undo)
            return "put back a \(r.type)"
        case 14:
            guard let a = s.notes.randomElement(using: &random), let b = s.todos.randomElement(using: &random) else { return "nothing" }
            l.link(a.ref, to: b.ref, undo: undo)
            return "link"
        case 15:
            guard let r = all.randomElement(using: &random), r.type != .note else { return "nothing" }
            l.rename(r, "Renamed \(word)", undo: undo)
            return "rename a \(r.type)"
        case 16:
            guard let link = s.links.randomElement(using: &random) else { return "nothing" }
            l.unlink(link.from, link.to, undo: undo)
            return "unlink"
        case 17, 18:
            let places = [NotePlace(), areas.randomElement(using: &random).map { NotePlace(area: $0.id) }, projects.randomElement(using: &random).map { NotePlace(project: $0.id) },
                          folders.randomElement(using: &random).map { NotePlace(folder: $0.id) }].compactMap(\.self)
            l.addFolder("Folder \(word)", in: places.randomElement(using: &random)!, undo: undo)
            return "add folder"
        case 19:
            guard let n = s.notes.randomElement(using: &random), let f = folders.randomElement(using: &random) else { return "nothing" }
            l.moveNotes([n.id], to: NotePlace(folder: f.id), undo: undo)
            return "move a note to a folder"
        case 20, 21:
            guard let f = folders.randomElement(using: &random), let to = folders.randomElement(using: &random) else { return "nothing" }
            l.moveFolder(f.id, to: Bool.random(using: &random) ? NotePlace(folder: to.id) : NotePlace(area: areas.randomElement(using: &random)?.id), undo: undo)
            return "move a folder"
        case 22: if undo.canUndo { undo.undo() }; return "undo"
        default: if undo.canRedo { undo.redo() }; return "redo"
        }
    }

    @Test func whatWasRolledBackNeverShows() throws {
        struct Stop: Error {}
        let l = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        l.addTodo("Milk", at: .inbox)
        #expect(throws: Stop.self) { try l.store.db.write { db in try db.execute(sql: "DELETE FROM view"); throw Stop() } }
        l.reload()
        #expect(l.snapshot.todos.map(\.title) == ["Milk"])
        l.addTodo("Bread", at: .inbox)
        #expect(l.snapshot == Library(store: l.store).snapshot)
    }

    /// Another process, such as the CLI, writes to the same file on a connection of its own.
    @Test func whatAnotherProcessWritesIsReadToo() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).sqlite").path
        defer { for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file + end) } }
        let here = Library(store: try ReplicaStore(path: file, actor: .user(device: "mac"), node: "mac"))
        let there = Library(store: try ReplicaStore(path: file, actor: .user(device: "mac"), node: "cli"))
        here.addTodo("Mine", at: .inbox)
        there.reload()
        there.addTodo("Theirs", at: .inbox)
        here.addTodo("Mine again", at: .inbox)
        here.reload()
        #expect(Set(here.snapshot.todos.map(\.title)) == ["Mine", "Theirs", "Mine again"])
        #expect(here.snapshot == Library(store: here.store).snapshot)
    }
}

struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64
    init(_ seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
