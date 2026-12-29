import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// How each list looks in the sidebar and as a page title: Things' icons and colours.
extension ListID {
    /// The built-in lists, in the Go menu's order. ⌘1…⌘5 go to the first five, and ⌘6 to All Notes. Anytime is only there and
    /// in search: in the sidebar each area has its own to-dos.
    static let builtIn: [ListID] = [.inbox, .today, .upcoming, .anytime, .logbook, .trash]

    /// The built-in lists Things keeps out of the sidebar, in its View › Go To order.
    static let goToOnly: [ListID] = [.allProjects, .deadlines, .repeating]

    /// The lists of notes that are in no one area: Handwritten once it holds something, and Agent Notes always, since a note
    /// for Nightly can be left there first.
    static func noteLists(in s: LibrarySnapshot) -> [ListID] { [.notes] + (s.hasNotes(in: .handwritten) ? [.handwritten] : []) + [.journal] }

    /// What an area has under it before its projects: its blog once it has a post, or a site to put one on.
    static func parts(of a: Area, in s: LibrarySnapshot) -> [ListID] {
        [.areaTodos(a.id), .areaNotes(a.id)] + (a.blog != nil || s.hasNotes(in: .areaBlog(a.id)) ? [.areaBlog(a.id)] : [])
    }

    /// What a part of an area is called under its area, where the area's name goes without saying.
    var partTitle: String? {
        switch self {
        case .areaTodos: "To-Dos"
        case .areaNotes: "Notes"
        case .areaBlog: "Blog"
        default: nil
        }
    }

    /// Whether a note's own place goes without saying here: in the list itself, or in one of its area's.
    func isPlain(_ home: ListID) -> Bool {
        switch self {
        case .areaNotes(let id), .areaBlog(let id): home == self || home == .area(id)
        default: home == self
        }
    }

    func title(in snapshot: LibrarySnapshot) -> String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .anytime: "Anytime"
        case .logbook: "Logbook"
        case .trash: "Trash"
        case .allProjects: "All Projects"
        case .deadlines: "Deadlines"
        case .repeating: "Repeating"
        case .notes: "All Notes"
        case .handwritten: "Handwritten"
        case .journal: "Agent Notes"
        case .area(let id): snapshot.area(id)?.title ?? "Area"
        case .areaTodos(let id), .areaNotes(let id), .areaBlog(let id): [snapshot.area(id)?.title ?? "", partTitle ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        case .project(let id): snapshot.project(id)?.title ?? "Project"
        case .folder(let id): snapshot.folder(id)?.name ?? "Folder"
        }
    }

    /// The sidebar's outline icon.
    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "star"
        case .upcoming: "calendar"
        case .anytime: "menubar.rectangle"
        case .logbook: "checkmark"
        case .trash: "trash"
        case .allProjects: "circle.grid.2x1"
        case .deadlines: "flag.fill"
        case .repeating: "repeat"
        case .notes: "note.text"
        case .handwritten: "pencil"
        case .journal: "moon"
        case .area: "square.stack"
        case .areaTodos: "checkmark.square"
        case .areaNotes: "note.text"
        case .areaBlog: "newspaper"
        case .project: "circle"
        case .folder: "folder"
        }
    }

    /// The page title's icon: Today's star is filled there, as in the mockups.
    var titleSymbol: String { self == .today ? "star.fill" : symbol }

    var tint: Color {
        switch self {
        case .inbox: Palette.blue
        case .today: Palette.star
        case .upcoming: Palette.upcoming
        case .anytime: Palette.anytime
        case .logbook: Palette.logbook
        case .trash, .area, .areaTodos: Palette.metaIcon
        case .project, .allProjects, .repeating: Palette.blue
        case .deadlines: Palette.due
        case .notes, .areaNotes, .areaBlog, .folder: Palette.note
        case .handwritten: Palette.metaIcon
        case .journal: Palette.journal
        }
    }

    /// Whether rows here name their project or area: lists that gather to-dos from everywhere.
    var showsContext: Bool {
        switch self {
        case .today, .upcoming, .logbook, .trash, .inbox, .deadlines, .repeating: true
        case .anytime, .area, .areaTodos, .project, .allProjects, .notes, .handwritten, .journal, .areaNotes, .areaBlog, .folder: false
        }
    }

    /// Lists whose to-dos are ordered by Today's own key (Upcoming's days become Today's order when they arrive).
    var usesTodayOrder: Bool { self == .today || self == .upcoming }
}

/// Agents are told apart by colour, as in the mockups: a strong colour for the initial and name, and a pale tint
/// behind the badge.
enum AgentStyle {
    private static let known: [String: (UInt32, UInt32)] = [
        "claude code": (0xA0430F, 0xFCEBDD), "claude": (0xA0430F, 0xFCEBDD),
        "nightly": (0x4B47C9, 0xECEBFC),
        "claude duet": (0x7A3FB0, 0xF1E8FA),
        "muse": (0x0B6E66, 0xE0F4F1),
        "scout": (0xB4236B, 0xFBE6F0),
    ]
    private static let others: [(UInt32, UInt32)] = [(0x7A4BC9, 0xF0EAFB), (0x2E7D32, 0xE6F2E6), (0x1565C0, 0xE3EEFA), (0x8D6E00, 0xF7F0D9)]

    /// What it's called on screen. The server knows it by lowercase letters, digits and dashes: "claude-code" is Claude Code.
    static func name(_ name: String) -> String { AgentName.title(of: name) }

    private static func pair(_ name: String) -> (UInt32, UInt32) {
        let name = self.name(name)
        if let p = known[name.lowercased()] { return p }
        let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
        return others[sum % others.count]
    }

    static func color(_ name: String) -> Color { Color(hex: pair(name).0) }

    /// The badge's background: the pale tint in light mode, the colour faintly in dark mode.
    static func tint(_ name: String) -> Color {
        let (strong, pale) = pair(name)
        return Color(light: Color(hex: pale), dark: Color(hex: strong, alpha: 0.28))
    }

    /// The name on the badge: the strong colour, lightened in dark mode to stay readable.
    static func text(_ name: String) -> Color {
        let strong = Color(hex: pair(name).0)
        return Color(light: strong, dark: strong.mix(with: .white, by: 0.55, in: .device))
    }

    static func initial(_ name: String) -> String { name.first.map { String($0).uppercased() } ?? "?" }
}

/// An area's icon, after the mockups: a briefcase for work, a house for home, otherwise a stack.
func areaSymbol(_ title: String) -> String {
    let t = title.lowercased()
    if ["work", "job", "office", "business", "career"].contains(where: t.contains) { return "briefcase" }
    if ["personal", "home", "family", "house", "life"].contains(where: t.contains) { return "house" }
    return "square.stack"
}

extension ListID {
    /// As below, and the Inbox only where there is one.
    @MainActor func exists(in library: Library) -> Bool { self == .inbox ? library.hasInbox : exists(in: library.snapshot) }

    /// Built-in lists always exist; an area, project or folder may have been deleted, or finished, since.
    func exists(in s: LibrarySnapshot) -> Bool {
        switch self {
        case .area(let id), .areaTodos(let id), .areaNotes(let id), .areaBlog(let id): s.area(id) != nil
        case .project(let id): s.project(id) != nil
        case .folder(let id): s.folder(id) != nil
        default: true
        }
    }
}

extension UTType {
    /// To-dos dragged within Bureau: between sections, onto the sidebar. Declared in project.yml.
    nonisolated static let bureauTodos = UTType(exportedAs: "com.merimerimeri.bureau.todo-ids")
    /// A checklist item dragged within its card, which nothing else takes. Declared in project.yml.
    nonisolated static let bureauChecklistItem = UTType(exportedAs: "com.merimerimeri.bureau.checklist-item")
}

/// What a dragged to-do carries: its ids, and its titles as text for other apps.
nonisolated struct TodoDrag: Codable, Transferable, Hashable {
    var ids: [UUID]
    var text: String

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .bureauTodos)
        ProxyRepresentation(exporting: \.text)
    }
}
