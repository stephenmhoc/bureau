/// The built-in to-do lists, in sidebar order. Placeholder until M1 builds the real sidebar.
enum ListKind: String, CaseIterable, Identifiable {
    case inbox, today, upcoming, anytime, someday, logbook

    var id: Self { self }

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .anytime: "Anytime"
        case .someday: "Someday"
        case .logbook: "Logbook"
        }
    }

    var systemImage: String {
        switch self {
        case .inbox: "tray"
        case .today: "star"
        case .upcoming: "calendar"
        case .anytime: "square.stack"
        case .someday: "archivebox"
        case .logbook: "book.closed"
        }
    }
}
