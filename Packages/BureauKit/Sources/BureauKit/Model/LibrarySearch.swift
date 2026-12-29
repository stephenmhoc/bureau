import BureauCore
import BureauEngine
import Foundation
import Observation

/// What a search looks among, as its results are told apart.
public enum SearchScope: String, CaseIterable, Hashable, Sendable {
    case all, todos, notes, handwritten, journal

    public var title: String {
        switch self {
        case .all: "All"
        case .todos: "To-Dos"
        case .notes: "Notes"
        case .handwritten: "Handwritten"
        case .journal: "Agent Notes"
        }
    }

    /// What one result of the kind is called.
    public var one: String {
        switch self {
        case .all: ""
        case .todos: "To-Do"
        case .notes: "Note"
        case .handwritten: "Handwritten"
        case .journal: "Agent Note"
        }
    }

    /// The kind a note is found under. nil for a note to Nightly, which no search finds.
    public init?(_ note: Note) {
        switch note.kind {
        case .note: self = .notes
        case .handwritten: self = .handwritten
        case .journal: self = .journal
        case .nightlyNote: return nil
        }
    }
}

/// A to-do a search found, with the words of its title, and those of its notes or checklist when they're what matched.
public struct FoundTodo: Hashable, Sendable {
    public var todo: Todo
    public var title: MarkedText
    public var excerpt: MarkedText?

    init(_ todo: Todo, _ words: SearchWords) {
        self.todo = todo
        title = MarkedText(todo.title, words.marks(in: todo.title))
        excerpt = FoundNote.excerpt(([todo.notes] + todo.checklist.map(\.title)).joined(separator: "\n"), words)
    }
}

/// One result, of either kind.
public enum SearchHit: Identifiable, Hashable, Sendable {
    case todo(FoundTodo), note(FoundNote)

    public var id: UUID {
        switch self {
        case .todo(let t): t.todo.id
        case .note(let n): n.id
        }
    }

    public var scope: SearchScope {
        switch self {
        case .todo: .todos
        case .note(let n): SearchScope(n.note) ?? .notes
        }
    }

    public var title: MarkedText {
        switch self {
        case .todo(let t): t.title
        case .note(let n): n.title
        }
    }

    public var excerpt: MarkedText? {
        switch self {
        case .todo(let t): t.excerpt
        case .note(let n): n.excerpt
        }
    }
}

/// Everything a search found, best first, with to-dos done long ago after the rest.
public struct SearchResults: Hashable, Sendable {
    public var hits: [SearchHit] = []
    /// How many there are of each kind, which can be more than `hits` has.
    public var counts: [SearchScope: Int] = [:]
    public init() {}

    public func count(_ scope: SearchScope) -> Int { scope == .all ? counts.values.reduce(0, +) : counts[scope] ?? 0 }
    public func hits(in scope: SearchScope) -> [SearchHit] { scope == .all ? hits : hits.filter { $0.scope == scope } }
    /// The kinds to choose between: those with something, and All.
    public var scopes: [SearchScope] { SearchScope.allCases.filter { $0 == .all || count($0) > 0 } }
}

/// A search of everything as it's typed. It looks off the main thread, and what it found last stays until there's something new.
@MainActor
@Observable
public final class LibrarySearch {
    public private(set) var results = SearchResults()
    /// What `results` are for.
    public private(set) var query = ""

    public init() {}

    public func update(_ query: String, library: Library) async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else {
            if !results.hits.isEmpty || !self.query.isEmpty { (results, self.query) = (SearchResults(), "") }
            return
        }
        let new = await library.findEverything(q)
        guard !Task.isCancelled else { return }
        if new != results { results = new }
        self.query = q
    }
}

public extension Library {
    /// To-dos and notes with every word of a search, as `search` and `findNotes` find them, in one order.
    /// - Parameter limit: how many of each kind come back.
    func findEverything(_ query: String, limit: Int = 100) async -> SearchResults {
        await Self.findEverything(query, limit: limit, store, snapshot)
    }

    @concurrent private nonisolated static func findEverything(_ query: String, limit: Int, _ store: ReplicaStore, _ s: LibrarySnapshot) async -> SearchResults {
        let words = SearchWords(query)
        var out = SearchResults(), done: [SearchHit] = []
        var shown: [SearchScope: Int] = [:]
        func isRoom(_ scope: SearchScope) -> Bool {
            out.counts[scope, default: 0] += 1
            guard shown[scope, default: 0] < limit else { return false }
            shown[scope, default: 0] += 1
            return true
        }
        let refs = (try? store.search(query, types: [.todo, .note], limit: 5000)) ?? []
        // Those with a word only in a tag or a notebook's name, which the index hasn't, come after.
        let notes = matches(query, store, s, indexed: refs.filter { $0.type == .note }), kept = Set(notes.map(\.id)), indexed = Set(refs.map(\.id))
        for ref in refs + notes.filter({ !indexed.contains($0.id) }).map(\.ref) {
            if Task.isCancelled { break }
            if ref.type == .todo {
                guard let t = s.todo(ref.id), t.isOpen || t.isDone else { continue }
                // Many done ones never take the place of those that are open.
                if t.isDone {
                    out.counts[.todos, default: 0] += 1
                    if done.count < limit { done.append(.todo(FoundTodo(t, words))) }
                } else if isRoom(.todos) { out.hits.append(.todo(FoundTodo(t, words))) }
            } else if kept.contains(ref.id), let n = s.note(ref.id), let scope = SearchScope(n), isRoom(scope) {
                out.hits.append(.note(FoundNote(n, words)))
            }
        }
        out.hits += done.prefix(max(0, limit - shown[.todos, default: 0]))
        return out
    }
}
