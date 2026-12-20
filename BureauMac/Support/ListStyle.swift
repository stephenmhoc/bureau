import BureauKit
import SwiftUI
import UniformTypeIdentifiers

/// How each list looks in the sidebar and as a page title: Things' icons and colours.
extension ListID {
    /// The built-in lists, in sidebar order. ⌘1…⌘6 go to the first six.
    static let builtIn: [ListID] = [.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash]

    func title(in snapshot: LibrarySnapshot) -> String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .anytime: "Anytime"
        case .someday: "Someday"
        case .logbook: "Logbook"
        case .trash: "Trash"
        case .area(let id): snapshot.area(id)?.title ?? "Area"
        case .project(let id): snapshot.project(id)?.title ?? "Project"
        }
    }

    var symbol: String {
        switch self {
        case .inbox: "tray"
        case .today: "star.fill"
        case .upcoming: "calendar"
        case .anytime: "square.stack"
        case .someday: "archivebox"
        case .logbook: "checkmark.square"
        case .trash: "trash"
        case .area: "cube"
        case .project: "circle"
        }
    }

    var tint: Color {
        switch self {
        case .inbox: .blue
        case .today: .yellow
        case .upcoming: .red
        case .anytime: .teal
        case .someday: .brown
        case .logbook: .green
        case .trash: .secondary
        case .area: .secondary
        case .project: .blue
        }
    }

    /// Whether rows here name their project or area: lists that gather to-dos from everywhere.
    var showsContext: Bool {
        switch self {
        case .today, .upcoming, .logbook, .trash, .inbox: true
        case .anytime, .someday, .area, .project: false
        }
    }

    /// Lists whose to-dos are ordered by Today's own key (Upcoming's days become Today's order when they arrive).
    var usesTodayOrder: Bool { self == .today || self == .upcoming }
}

/// Agents are told apart by colour, as in the mockups.
enum AgentStyle {
    static func color(_ name: String) -> Color {
        switch name.lowercased() {
        case "nightly": return .indigo
        case "muse": return .teal
        case "claude code", "claude": return .orange
        default:
            let palette: [Color] = [.pink, .purple, .mint, .cyan, .brown, .green]
            let sum = name.unicodeScalars.reduce(0) { $0 &+ Int($1.value) }
            return palette[sum % palette.count]
        }
    }

    static func initial(_ name: String) -> String { name.first.map { String($0).uppercased() } ?? "?" }
}

extension UTType {
    /// To-dos dragged within Bureau: between sections, onto the sidebar. Declared in project.yml.
    nonisolated static let bureauTodos = UTType(exportedAs: "com.merimerimeri.bureau.todo-ids")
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
