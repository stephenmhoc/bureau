import AppKit
import BureauKit
import Observation
import SwiftUI
import UserNotifications

/// Settings › General, as Things has them: when completed items go to the Logbook, the Dock badge, the appearance,
/// whether Today is grouped and where Quick Entry saves. Kept in UserDefaults under these keys; the views read them with `@AppStorage`.
enum GeneralPreferences {
    static let logModeKey = PreferenceKeys.logMode
    static let badgeKey = BadgeCount.key
    static let appearanceKey = PreferenceKeys.appearance
    static let groupTodayKey = PreferenceKeys.groupToday
    static let quickEntryDestinationKey = "quickEntrySavesTo"

    static var appearance: AppAppearance { read(appearanceKey) ?? .automatic }
    static var quickEntryDestination: QuickEntryDestination { read(quickEntryDestinationKey) ?? .inbox }

    private static func read<T: RawRepresentable<String>>(_ key: String) -> T? {
        UserDefaults.standard.string(forKey: key).flatMap { T(rawValue: $0) }
    }

    /// Once the app has finished launching, applies the appearance and keeps the Dock badge in step with the library.
    /// Not sooner: touching `NSApplication.shared` from the App's init makes a second application, and a badge set
    /// before launch finishes isn't shown.
    @MainActor static func startAfterLaunch(_ model: AppModel) {
        DockBadge.shared.startAfterLaunch(model)
    }
}

extension AppAppearance {
    var nsAppearance: NSAppearance? {
        switch self {
        case .automatic: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    func apply() { NSApplication.shared.appearance = nsAppearance }

    /// At launch: leaves Automatic alone, so a debug launch argument can still set it.
    static func applySaved() {
        let saved = GeneralPreferences.appearance
        if saved != .automatic { saved.apply() }
    }
}

/// Where a to-do from Quick Entry goes when nothing typed says otherwise.
enum QuickEntryDestination: String, CaseIterable {
    case inbox, today, anytime

    var title: String {
        switch self {
        case .inbox: "Inbox"
        case .today: "Today"
        case .anytime: "Default Area"
        }
    }
}

/// The Dock icon's badge: Today's count (or Today's and the Inbox's), as Settings › General chooses, kept in step with
/// the library whatever changes it, here, by sync or at midnight. Shows nothing at zero.
@MainActor
final class DockBadge {
    static let shared = DockBadge()

    private weak var model: AppModel?
    private var defaultsObserver: (any NSObjectProtocol)?

    private var launchObserver: (any NSObjectProtocol)?

    func startAfterLaunch(_ model: AppModel) {
        self.model = model
        launchObserver = NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                AppAppearance.applySaved()
                self?.follow()
            }
        }
    }

    private func follow() {
        if let launchObserver { NotificationCenter.default.removeObserver(launchObserver) }
        launchObserver = nil
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.update() }
        }
        track()
    }

    /// Re-reads after every change to what the badge shows: the library replaced, its snapshot or its day.
    private func track() {
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            Task { @MainActor in self?.track() }
        }
    }

    private func update() {
        let n = model?.library.map { BadgeCount.chosen.count(in: $0.snapshot, on: $0.today) } ?? 0
        let label = n > 0 ? String(n) : nil
        if label != nil { askOnce() }
        let tile = NSApplication.shared.dockTile
        if tile.badgeLabel != label { tile.badgeLabel = label }
    }

    private var asked = false

    /// macOS shows an app's Dock badge only once it may notify with badges (System Settings › Notifications ›
    /// Badge application icon), so the first badge asks, as the first reminder does, for both.
    private func askOnce() {
        guard !asked else { return }
        asked = true
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: Reminders.authorizationOptions)
            await self.model?.reminders.readPermission()
            // Shown afresh, now that it may be.
            NSApplication.shared.dockTile.badgeLabel = nil
            self.update()
        }
    }
}
