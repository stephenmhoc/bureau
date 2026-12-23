import BureauCore
import Foundation

public extension Scan {
    /// "Page 2 of Offsite", or only "Offsite" for a notebook of one page: what its image is called on its own.
    var pageName: String { pages > 1 ? "Page \(page) of \(document)" : document }

    /// "reMarkable, page 2 of Offsite".
    var place: String {
        let page = pages > 1 ? "page \(page) of \(document)" : document
        return [from.isEmpty ? "Handwritten" : from, page].filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// "Transcribed by Nightly".
    var readBy: String { reader.map { "Transcribed by \($0)" } ?? "Not transcribed yet" }

    /// The same notebook on the tablet, wherever its page is.
    internal var notebook: [String] { folder + [document] }
}

public extension Note {
    /// The image of the page it was written on, an attachment that its text doesn't show.
    var page: UUID? { kind == .handwritten ? scan?.image : nil }
    /// Nobody has read the handwriting yet, nor have I typed what it says.
    var isUnread: Bool { page != nil && scan?.reader == nil && body.allSatisfy(\.isWhitespace) }

    /// The images and files that go with it when it leaves Bureau: its page, then those its text shows.
    var attachments: [UUID] {
        let shown = AttachmentLink.ids(in: body)
        return page.map { p in [p] + shown.filter { $0 != p } } ?? shown
    }

    /// When it was first written: on paper, for a handwritten one, whenever it was brought in.
    func written(_ calendar: Calendar = .current) -> Date { page == nil ? createdAt : scan?.written.flatMap(Day.init)?.date(calendar: calendar) ?? createdAt }

    /// The date a list goes by, in its rows and its groups.
    func date(in list: ListID, by order: NoteOrder, calendar: Calendar = .current) -> Date {
        list == .journal ? createdAt : order.by == .created || order.by == .notebook ? written(calendar) : editedAt
    }
}

public extension Todo {
    /// The handwritten note it was found on.
    var pageNote: UUID? {
        guard let source, source.hasPrefix(Self.scan) else { return nil }
        return UUID(uuidString: String(source.dropFirst(Self.scan.count).prefix { $0 != "#" }))
    }
    private static let scan = "scan:"
}

/// A to-do on a handwritten page: one that was found there, or one I already had that says the same.
public struct PageTodo: Hashable, Sendable, Identifiable {
    public var todo: Todo
    /// It was mine before the page was read: only linked, never made again.
    public var isSame: Bool
    public var id: UUID { todo.id }
    /// Waiting for me to add it or not.
    public var isSuggested: Bool { !isSame && todo.state == .suggested }
}

public extension LibrarySnapshot {
    /// The to-dos on a handwritten page, those I turned down left out. Mine from before come first, then the others as they were found.
    func pageTodos(of note: Note) -> [PageTodo] {
        guard note.page != nil else { return [] }
        var same: Set<UUID> = [], found: Set<UUID> = []
        for l in links {
            guard let other = l.other(than: note.ref), other.type == .todo else { continue }
            if l.kind == Link.same { same.insert(other.id) }
            found.insert(other.id)
        }
        // Ids sort by when they were made.
        return found.sorted { $0.uuidString < $1.uuidString }.compactMap { id -> PageTodo? in
            guard let t = todo(id), t.state != .dismissed else { return nil }
            // One made from this page is never a copy of itself.
            let isFound = t.pageNote == note.id
            return isFound || same.contains(id) ? PageTodo(todo: t, isSame: !isFound) : nil
        }
    }

    /// A suggestion from a page that isn't recent stays on its page: a notebook brought in whole would bury Today. One whose page
    /// was deleted is nowhere until the page is put back. Only what's still suggested: one I've added is mine, wherever its page is.
    internal func isForToday(_ suggestion: Todo, _ today: Day, _ calendar: Calendar) -> Bool {
        guard let id = suggestion.pageNote else { return true }
        guard let note = note(id) else { return false }
        return Day(note.written(calendar), calendar: calendar).days(until: today, calendar: calendar) <= 7
    }
}

extension Library {
    /// What's still suggested on these pages, which can't come back, goes too. If I'd added one on another device that hasn't
    /// synced, it's in the Trash rather than gone.
    func dropSuggestions(of notes: Set<UUID>) {
        for t in snapshot.todos where t.state == .suggested && t.pageNote.map(notes.contains) == true { takeAway(t.ref) }
    }
}

public extension Library {
    /// Adds what's suggested on a page to my list, all as one step.
    func acceptAll(_ page: [PageTodo], undo: UndoManager? = nil) {
        let ids = page.filter(\.isSuggested).map(\.id)
        guard !ids.isEmpty else { return }
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping() }
        for id in ids { accept(id, undo: undo) }
        undo?.setActionName(ids.count == 1 ? "Add To-Do" : "Add To-Dos")
    }

    /// Takes a to-do off a page: a suggestion is turned down, and one I had already is only no longer linked to it.
    func dismiss(_ t: PageTodo, from note: Note, undo: UndoManager? = nil) {
        if t.isSame { unlink(note.ref, t.todo.ref, undo: undo) } else { dismiss(t.id, undo: undo) }
    }
}
