import BureauKit
import Foundation
import Observation

/// Somewhere to go in the app, asked for from outside it: a link, a widget, Siri or Spotlight.
nonisolated enum AppRoute: Hashable, Sendable {
    case list(ListID)
    /// A to-do, note, project or area, whichever has this id.
    case record(UUID)
    /// A new to-do, opened filled in and not saved, so that nothing outside Bureau can add one unseen.
    case add(title: String, notes: String, list: ListID?)
    /// A new note, with nothing in it. No link asks for this one: it would write a note nobody wanted.
    case newNote
}

/// A `bureau://` link. Any web page or app can open one, so everything in it is untrusted: links only show things and
/// fill in a new to-do, and one that would connect to a server waits for the person to agree.
///
/// - `bureau://show?id=today`, or the id of a to-do, note, project or area.
/// - `bureau://add?title=Buy%20milk&notes=…&list=…`
/// - `bureau://connect?…`, a setup link.
nonisolated enum AppLink: Hashable, Sendable {
    case route(AppRoute)
    case setup(String)

    static let longestTitle = 500
    static let longestNotes = 10_000

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == "bureau", url.absoluteString.utf8.count <= 64_000,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        func value(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        switch parts.host?.lowercased() {
        case "show":
            guard let id = value("id") else { return nil }
            if let list = ListID(token: id) { self = .route(.list(list)) }
            else if let id = UUID(uuidString: id) { self = .route(.record(id)) }
            else { return nil }
        case "add":
            let title = Self.clean(value("title") ?? "", limit: Self.longestTitle, lines: false)
            let notes = Self.clean(value("notes") ?? "", limit: Self.longestNotes, lines: true)
            self = .route(.add(title: title, notes: notes, list: value("list").flatMap(ListID.init(token:))))
        case "connect":
            guard url.absoluteString.utf8.count <= 4_000 else { return nil }
            self = .setup(url.absoluteString)
        default:
            return nil
        }
    }

    /// See `Outside.clean`.
    static func clean(_ text: String, limit: Int, lines: Bool) -> String {
        Outside.clean(text, limit: limit, lines: lines)
    }

    static func show(_ list: ListID) -> URL { URL(string: "bureau://show?id=\(list.token)")! }
    static func show(_ id: UUID) -> URL { URL(string: "bureau://show?id=\(id.uuidString)")! }
    static func add(to list: ListID) -> URL { URL(string: "bureau://add?list=\(list.token)")! }
}

nonisolated extension ListID {
    /// The list's name in links and widget settings: `today`, `project:<id>`.
    var token: String {
        switch self {
        case .inbox: "inbox"
        case .today: "today"
        case .upcoming: "upcoming"
        case .anytime: "anytime"
        case .logbook: "logbook"
        case .trash: "trash"
        case .allProjects: "all-projects"
        case .deadlines: "deadlines"
        case .repeating: "repeating"
        case .notes: "notes"
        case .handwritten: "handwritten"
        case .journal: "journal"
        case .area(let id): "area:\(id.uuidString)"
        case .project(let id): "project:\(id.uuidString)"
        case .areaTodos(let id): "area-todos:\(id.uuidString)"
        case .areaNotes(let id): "area-notes:\(id.uuidString)"
        case .areaBlog(let id): "area-blog:\(id.uuidString)"
        case .folder(let id): "note-folder:\(id.uuidString)"
        }
    }

    init?(token: String) {
        let builtIn: [ListID] = [.inbox, .today, .upcoming, .anytime, .logbook, .trash, .allProjects, .deadlines, .repeating,
                                 .notes, .handwritten, .journal]
        if let list = builtIn.first(where: { $0.token == token.lowercased() }) { self = list; return }
        // A widget or link from when there was a Someday, whose to-dos are in Anytime now.
        if token.lowercased() == "someday" { self = .anytime; return }
        let parts = token.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let id = UUID(uuidString: String(parts[1])) else { return nil }
        switch parts[0] {
        // A folder of notes, before 0.7, was an area that held only those. One as they are since 0.8 is `note-folder`.
        case "area", "folder": self = .area(id)
        case "area-todos": self = .areaTodos(id)
        case "area-notes": self = .areaNotes(id)
        case "area-blog": self = .areaBlog(id)
        case "note-folder": self = .folder(id)
        case "project": self = .project(id)
        default: return nil
        }
    }
}

/// Carries a route from wherever it arrived to the window that will show it.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()
    private(set) var pending: AppRoute?

    func open(_ route: AppRoute) { pending = route }

    /// For the window that shows it, so no other window does.
    func take() -> AppRoute? {
        defer { pending = nil }
        return pending
    }
}
