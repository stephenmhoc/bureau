import BureauKit
import Foundation

/// Settings both apps have, kept in UserDefaults under the same keys; views read them with `@AppStorage`.
nonisolated enum PreferenceKeys {
    static let logMode = "moveCompletedToLogbook"
    static let appearance = "appearance"
    static let agentNotices = "agentsCanNotify"
    static let groupToday = "groupTodayByProjectOrArea"
}

extension ListSession.LogMode {
    var title: String {
        switch self {
        case .immediately: "Immediately"
        case .daily: "Daily"
        case .manually: "Manually"
        }
    }
}

/// What the app icon's badge counts.
nonisolated enum BadgeCount: String, CaseIterable, Sendable {
    case none, today, todayAndInbox

    static let key = "badgeCount"
    static var chosen: BadgeCount { UserDefaults.standard.string(forKey: key).flatMap(BadgeCount.init) ?? .today }

    var title: String {
        switch self {
        case .none: "None"
        case .today: "Today"
        case .todayAndInbox: "Today + Inbox"
        }
    }

    /// The number shown, as the sidebar counts them. With no area to go to, one for today is in the Inbox too: it counts once.
    func count(in s: LibrarySnapshot, on day: Day) -> Int {
        switch self {
        case .none: 0
        case .today: s.badge(.today, today: day)
        case .todayAndInbox: s.badge(.today, today: day) + s.badge(.inbox, today: day) - s.list(.today, today: day).allTodos.count { $0.inInbox }
        }
    }
}

nonisolated enum AppAppearance: String, CaseIterable, Sendable {
    case automatic, light, dark

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
