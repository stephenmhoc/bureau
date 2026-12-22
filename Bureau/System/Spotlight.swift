import AppIntents
import BureauKit
import CoreSpotlight
import Foundation
import os

/// Keeps open to-dos, notes, projects and areas in this device's Spotlight, and takes them out once they're done, deleted or
/// this device is disconnected. Only what changed is written, in one pass at a time.
@MainActor
final class SpotlightIndex {
    /// Only ids are kept between launches, to find what to take out: never titles.
    private struct Indexed: Codable, Equatable {
        var todos: Set<UUID> = []
        var lists: Set<String> = []
        /// nil from a version that had no notes.
        var notes: Set<UUID>?
    }

    private static let key = "spotlightIndexed"
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "spotlight")
    /// Safe to use from any thread.
    private nonisolated(unsafe) let index = CSSearchableIndex(name: "bureau", protectionClass: .completeUntilFirstUserAuthentication)
    private var todos: [UUID: Todo] = [:]
    private var lists: [String: ListEntity] = [:]
    private var notes: [UUID: Note] = [:]
    /// The project names to-dos show, whose change means writing them again.
    private var names: [UUID: String] = [:]
    private var pass: Task<Void, Never>?

    /// Brings Spotlight up to date with `snapshot`, nil when disconnected. Awaiting it waits until it's written.
    func update(_ snapshot: LibrarySnapshot?) async {
        let previous = pass
        let task = Task {
            await previous?.value
            guard let snapshot else { await clear(); return }
            await write(snapshot)
        }
        pass = task
        await task.value
    }

    /// What belongs in Spotlight: open to-dos, except in a project that's finished, and open projects and areas.
    static func contents(_ s: LibrarySnapshot) -> (todos: [Todo], lists: [ListEntity]) {
        let todos = s.todos.filter { t in t.isOpen && !t.title.isEmpty && (s.project(s.projectID(of: t))?.isOpen ?? true) }
        let lists = ListEntity.all(in: s).filter { e in !ListEntity.builtIn.contains { $0.id == e.id } }
        return (todos, lists)
    }

    /// Everything but what an agent and I say to each other at night.
    static func notes(_ s: LibrarySnapshot) -> [Note] { s.notes(in: .notes).filter { !$0.isBlank } }

    private func write(_ s: LibrarySnapshot) async {
        let (wantedTodos, wantedLists) = Self.contents(s), wantedNotes = Self.notes(s)
        let last = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Indexed.self, from: $0) } ?? Indexed()
        let now = Indexed(todos: Set(wantedTodos.map(\.id)), lists: Set(wantedLists.map(\.id)), notes: Set(wantedNotes.map(\.id)))
        let newNames = Dictionary(uniqueKeysWithValues: s.projects.map { ($0.id, $0.title) } + s.areas.map { ($0.id, $0.title) })
        let changedTodos = wantedTodos.filter { t in
            let home = s.projectID(of: t) ?? t.area
            return todos[t.id] != t || home.map { newNames[$0] != names[$0] } ?? false
        }
        let changedLists = wantedLists.filter { e in lists[e.id].map { $0.name != e.name || $0.area != e.area } ?? true }
        let changedNotes = wantedNotes.filter { n in
            let home = n.project ?? n.area
            return notes[n.id] != n || home.map { newNames[$0] != names[$0] } ?? false
        }
        let lastNotes = last.notes ?? [], goneNotes = lastNotes.subtracting(now.notes ?? [])
        let goneTodos = last.todos.subtracting(now.todos), goneLists = last.lists.subtracting(now.lists)
        do {
            // Recorded before writing, so nothing written can be forgotten if this is cut short.
            save(Indexed(todos: last.todos.union(now.todos), lists: last.lists.union(now.lists), notes: lastNotes.union(now.notes ?? [])))
            if !goneTodos.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(goneTodos), ofType: TodoEntity.self) }
            if !goneLists.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(goneLists), ofType: ListEntity.self) }
            if !goneNotes.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(goneNotes), ofType: NoteEntity.self) }
            if !changedNotes.isEmpty { try await index.indexAppEntities(changedNotes.map { NoteEntity($0, in: s) }) }
            if !changedTodos.isEmpty { try await index.indexAppEntities(changedTodos.map { TodoEntity($0, in: s) }) }
            if !changedLists.isEmpty { try await index.indexAppEntities(changedLists) }
            save(now)
            todos = Dictionary(uniqueKeysWithValues: wantedTodos.map { ($0.id, $0) })
            lists = Dictionary(uniqueKeysWithValues: wantedLists.map { ($0.id, $0) })
            notes = Dictionary(uniqueKeysWithValues: wantedNotes.map { ($0.id, $0) })
            names = newNames
            if !changedLists.isEmpty || !goneLists.isEmpty { BureauShortcuts.updateAppShortcutParameters() }
        } catch {
            Self.log.error("Couldn't update Spotlight: \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public)")
        }
    }

    private func clear() async {
        do { try await index.deleteAllSearchableItems() } catch {
            Self.log.error("Couldn't clear Spotlight: \((error as NSError).code, privacy: .public)")
            return
        }
        (todos, lists, notes, names) = ([:], [:], [:], [:])
        UserDefaults.standard.removeObject(forKey: Self.key)
        BureauShortcuts.updateAppShortcutParameters()
    }

    private func save(_ indexed: Indexed) {
        UserDefaults.standard.set(try? JSONEncoder().encode(indexed), forKey: Self.key)
    }
}
