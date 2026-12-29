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
    private var phrasesWait = false
    private var notes: [UUID: Note] = [:]
    /// The project names to-dos show, whose change means writing them again.
    private var names: [UUID: String] = [:]
    private var pass: Task<Void, Never>?
    private var waiting: Task<Void, Never>?
    /// What's saved under `key`, read once: a list of every id is slow to read and write.
    private var indexed: Indexed?
    /// How long writing has to pause first. Nobody searches for a note while typing it.
    static let pause = Duration.seconds(5)

    /// Whether there's something `updateSoon` hasn't got to.
    var isWaiting: Bool { waiting != nil }

    /// Brings Spotlight up to date once there's been no change for a while.
    func updateSoon(_ snapshot: @escaping () -> LibrarySnapshot?) {
        waiting?.cancel()
        waiting = Task {
            try? await Task.sleep(for: Self.pause)
            // None is either disconnecting, which clears it at once, or a copy that can't be read for now.
            guard !Task.isCancelled else { return }
            guard let now = snapshot() else { waiting = nil; return }
            await update(now)
        }
    }

    /// Brings Spotlight up to date with `snapshot`, nil when disconnected. Awaiting it waits until it's written.
    func update(_ snapshot: LibrarySnapshot?) async {
        waiting?.cancel()
        waiting = nil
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
    nonisolated static func notes(_ s: LibrarySnapshot) -> [Note] { s.notes(in: .notes).filter { !$0.isBlank } }

    /// The notes that belong in it, and those of them that differ from what was written. Off the main thread, as there may be
    /// thousands.
    @concurrent private nonisolated static func notes(_ s: LibrarySnapshot, since written: [UUID: Note], renamed: Set<UUID>) async -> (all: [UUID: Note], changed: [Note]) {
        let wanted = notes(s)
        let changed = wanted.filter { n in written[n.id] != n || (n.folder ?? n.project ?? n.area).map(renamed.contains) ?? false }
        // Worked out here once, and kept for the entities.
        for n in changed { _ = n.displayTitle }
        return (Dictionary(uniqueKeysWithValues: wanted.map { ($0.id, $0) }), changed)
    }

    /// Notes as Spotlight reads them. Taking the Markdown out of thousands takes a while.
    @concurrent private nonisolated static func entities(_ notes: ArraySlice<Note>, in s: LibrarySnapshot) async -> [NoteEntity] {
        notes.map { NoteEntity($0, in: s, plain: $0.plainBody(limit: 20_000)) }
    }

    private func write(_ s: LibrarySnapshot) async {
        let (wantedTodos, wantedLists) = Self.contents(s)
        let last = indexed ?? UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Indexed.self, from: $0) } ?? Indexed()
        let newNames = Dictionary(uniqueKeysWithValues: s.projects.map { ($0.id, $0.title) } + s.areas.map { ($0.id, $0.title) } + s.folders.map { ($0.id, $0.title) })
        let changedTodos = wantedTodos.filter { t in
            let home = s.projectID(of: t) ?? t.area
            return todos[t.id] != t || home.map { newNames[$0] != names[$0] } ?? false
        }
        let changedLists = wantedLists.filter { e in lists[e.id].map { $0.name != e.name || $0.area != e.area } ?? true }
        indexed = last
        let renamed = Set(newNames.filter { names[$0.key] != $0.value }.keys).union(names.keys.filter { newNames[$0] == nil })
        let (wantedNotes, changedNotes) = await Self.notes(s, since: notes, renamed: renamed)
        let now = Indexed(todos: Set(wantedTodos.map(\.id)), lists: Set(wantedLists.map(\.id)), notes: Set(wantedNotes.keys))
        let lastNotes = last.notes ?? [], goneNotes = lastNotes.subtracting(now.notes ?? [])
        let goneTodos = last.todos.subtracting(now.todos), goneLists = last.lists.subtracting(now.lists)
        do {
            // Recorded before writing, so nothing written can be forgotten if this is cut short.
            save(Indexed(todos: last.todos.union(now.todos), lists: last.lists.union(now.lists), notes: lastNotes.union(now.notes ?? [])))
            if !goneTodos.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(goneTodos), ofType: TodoEntity.self) }
            if !goneLists.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(goneLists), ofType: ListEntity.self) }
            if !goneNotes.isEmpty { try await index.deleteAppEntities(identifiedBy: Array(goneNotes), ofType: NoteEntity.self) }
            // A few hundred at a time, or every note would be in memory twice at the first launch.
            for start in stride(from: 0, to: changedNotes.count, by: 200) {
                try await index.indexAppEntities(await Self.entities(changedNotes[start..<min(start + 200, changedNotes.count)], in: s))
            }
            if !changedTodos.isEmpty { try await index.indexAppEntities(changedTodos.map { TodoEntity($0, in: s) }) }
            if !changedLists.isEmpty { try await index.indexAppEntities(changedLists) }
            save(now)
            todos = Dictionary(uniqueKeysWithValues: wantedTodos.map { ($0.id, $0) })
            lists = Dictionary(uniqueKeysWithValues: wantedLists.map { ($0.id, $0) })
            notes = wantedNotes
            names = newNames
            if !changedLists.isEmpty || !goneLists.isEmpty { updatePhrases() }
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
        indexed = nil
        UserDefaults.standard.removeObject(forKey: Self.key)
        updatePhrases()
    }

    /// The lists Siri knows by name, which aren't given out while the phone is locked, so then it's done when I'm back.
    private func updatePhrases() {
        phrasesWait = Replica.isLocked()
        if !phrasesWait { BureauShortcuts.updateAppShortcutParameters() }
    }

    func updateWaitingPhrases() { if phrasesWait { updatePhrases() } }

    private func save(_ indexed: Indexed) {
        guard indexed != self.indexed else { return }
        self.indexed = indexed
        UserDefaults.standard.set(try? JSONEncoder().encode(indexed), forKey: Self.key)
    }
}
