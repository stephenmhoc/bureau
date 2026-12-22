import BureauKit
import Foundation
import UserNotifications

/// What the app icon's badge counts. A setting, kept under the Mac's key with the Mac's values.
nonisolated enum BadgeCount: String, CaseIterable, Sendable {
    case none, today, todayAndInbox

    static let key = "badgeCount"
    static var chosen: BadgeCount { UserDefaults.standard.string(forKey: key).flatMap(BadgeCount.init) ?? .today }

    func count(in s: LibrarySnapshot, on day: Day) -> Int {
        switch self {
        case .none: 0
        case .today: s.badge(.today, today: day)
        case .todayAndInbox: s.badge(.today, today: day) + s.badge(.inbox, today: day)
        }
    }
}

/// Sets the badge, and leaves a silent notification for each of the next midnights that sets it again, so it's right
/// in the morning even if Bureau hasn't run. Shown only once notifications are allowed, which the first reminder asks.
@MainActor
enum Badge {
    /// How many midnights ahead. They come out of the 64 notifications an app may have pending.
    static let days = 3
    private static let prefix = "badge-"

    static func update(_ snapshot: LibrarySnapshot?, now: Date = .now, calendar: Calendar = .current) async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().badgeSetting == .enabled else { return }
        guard let snapshot else {
            center.removePendingNotificationRequests(withIdentifiers: (1...days).map { "\(prefix)\($0)" })
            try? await center.setBadgeCount(0)
            return
        }
        let today = Day(now, calendar: calendar), chosen = BadgeCount.chosen
        try? await center.setBadgeCount(chosen.count(in: snapshot, on: today))
        for request in requests(snapshot, chosen, today: today, calendar: calendar) { try? await center.add(request) }
    }

    /// One a day, replacing the last ones by identifier. They have no text or sound, so iOS shows only the badge.
    static func requests(_ s: LibrarySnapshot, _ chosen: BadgeCount, today: Day, calendar: Calendar) -> [UNNotificationRequest] {
        (1...days).map { n in
            let day = today.adding(days: n, calendar: calendar)
            let content = UNMutableNotificationContent()
            content.badge = NSNumber(value: chosen.count(in: s, on: day))
            let at = DateComponents(year: day.year, month: day.month, day: day.day, hour: 0, minute: 0, second: 5)
            return UNNotificationRequest(identifier: "\(prefix)\(n)", content: content, trigger: UNCalendarNotificationTrigger(dateMatching: at, repeats: false))
        }
    }
}
