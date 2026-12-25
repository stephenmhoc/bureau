import BureauKit
import Foundation
import Observation
import UserNotifications
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Delivers to-do reminders as local notifications. What to schedule is BureauKit's `ReminderPlan`; this keeps the
/// notification center in step with it as the library changes (here or through sync), when the day changes and when
/// the Mac wakes, and turns the notification's actions back into library changes, which sync like any other.
///
/// Permission is asked for the first time there's a reminder to deliver, not at launch.
@MainActor
@Observable
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    enum Permission: Equatable {
        /// Not read yet.
        case unknown
        case notAsked
        case allowed
        case denied
    }

    private(set) var permission: Permission = .unknown
    /// A to-do whose reminder was clicked, for a main window to reveal and open. The window that does clears it.
    var revealing: UUID?
    /// Main windows open now.
    @ObservationIgnored var openWindows = 0

    /// Runs an action from a notification, keeping the app awake for what follows it. On iOS the app may have been
    /// launched in the background just for this.
    @ObservationIgnored var whileResponding: ((@escaping @MainActor () -> Void) async -> Void)?

    @ObservationIgnored private var library: Library?
    /// What's pending in the notification center, as last scheduled.
    @ObservationIgnored private var scheduled: [UUID: ReminderPlan.Item] = [:]
    /// Whether requests left from an earlier run have been cleared, which the first schedule does.
    @ObservationIgnored private var started = false
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var refill: Task<Void, Never>?
    @ObservationIgnored private var running = false
    @ObservationIgnored private var runAgain = false
    @ObservationIgnored private var observers: [any NSObjectProtocol] = []

    private var center: UNUserNotificationCenter { .current() }
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "reminders")
    /// What Bureau asks for, whichever comes first: a reminder to deliver or a Dock badge to show.
    static let authorizationOptions: UNAuthorizationOptions = [.alert, .sound, .badge]

    static var category: UNNotificationCategory {
        UNNotificationCategory(identifier: Action.category, actions: Action.offered.map { UNNotificationAction(identifier: $0.0, title: $0.1) }, intentIdentifiers: [])
    }

    private enum Action {
        static let category = "reminder"
        static let complete = "complete"
        static let snoozeQuarterHour = "snooze-15m"
        static let snoozeTomorrow = "snooze-tomorrow"
        static let snoozeHour = "snooze-1h"
        static let snoozeTonight = "snooze-tonight"

        #if os(macOS)
        static let offered = [(complete, "Complete"), (snoozeQuarterHour, "Remind Me in 15 Minutes"), (snoozeTomorrow, "Remind Me Tomorrow")]
        #else
        static let offered = [(complete, "Complete"), (snoozeHour, "In an Hour"), (snoozeTonight, "Tonight")]
        #endif
    }

    /// iOS keeps a few of the system's 64 for the badge at midnight.
    #if os(macOS)
    private static let limit = ReminderPlan.systemLimit
    #else
    private static let limit = ReminderPlan.systemLimit - Badge.days
    #endif

    override init() {
        super.init()
        // Set at launch, so a click that launched Bureau still arrives.
        center.delegate = self
        center.setNotificationCategories([Self.category])
        let reschedule: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.schedule() }
        }
        observers = [
            NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main, using: reschedule),
            NotificationCenter.default.addObserver(forName: .NSSystemTimeZoneDidChange, object: nil, queue: .main, using: reschedule),
            // Back from System Settings, notifications may have been turned on or off.
            NotificationCenter.default.addObserver(forName: Self.becameActive, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    Task { await self.readPermission(); self.schedule() }
                }
            },
        ]
        #if os(macOS)
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil,
                                                                           queue: .main, using: reschedule))
        #endif
        Task { await readPermission() }
    }

    #if os(macOS)
    private static let becameActive = NSApplication.didBecomeActiveNotification
    #else
    private static let becameActive = UIApplication.didBecomeActiveNotification
    #endif

    // MARK: Following the library

    /// Starts scheduling `library`'s reminders, replacing any library before.
    func attach(_ library: Library) {
        guard library !== self.library else { return }
        self.library = library
        follow(library)
        schedule()
    }

    /// Stops, and takes back every reminder, pending or shown, as when disconnecting.
    func detach() {
        library = nil
        debounce?.cancel()
        refill?.cancel()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        scheduled = [:]
    }

    /// Reschedules after every change to the snapshot, whatever made it.
    private func follow(_ library: Library) {
        withObservationTracking {
            _ = library.snapshot
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, self.library === library else { return }
                self.follow(library)
                self.schedule()
            }
        }
    }

    /// Reschedules shortly, once for a burst of changes such as typing a title or a sync.
    func schedule() {
        debounce?.cancel()
        debounce = Task {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await reconcile()
        }
    }

    /// Reschedules now, and returns once it's done: iOS may suspend the app straight after.
    func flush() async {
        debounce?.cancel()
        await reconcile()
        while running { try? await Task.sleep(for: .milliseconds(20)) }
    }

    private func reconcile() async {
        if running { runAgain = true; return }
        running = true
        defer { running = false }
        repeat {
            runAgain = false
            await reconcileOnce()
        } while runAgain
    }

    private func reconcileOnce() async {
        guard let library else { return }
        let plan = library.reminderPlan(limit: Self.limit)
        if permission == .unknown { await readPermission() }
        if permission == .notAsked, !plan.isEmpty {
            do { _ = try await center.requestAuthorization(options: Self.authorizationOptions) } catch {
                Self.log.error("Couldn't ask to send notifications: \(String(describing: error), privacy: .public)")
            }
            await readPermission()
        }
        guard permission == .allowed, self.library === library else { return }

        if !started {
            // Requests from the last run may be for to-dos since changed elsewhere; start from the plan.
            center.removeAllPendingNotificationRequests()
            scheduled = [:]
            started = true
        }
        let wanted = Dictionary(plan.items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let stale = scheduled.keys.filter { wanted[$0] == nil }.map(\.uuidString)
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
        scheduled = scheduled.filter { wanted[$0.key] != nil }
        var failed = 0
        for item in plan.items where scheduled[item.id] != item {
            // The same identifier replaces a request already pending. One that fails isn't recorded, so the next
            // schedule tries it again.
            do {
                try await center.add(Self.request(for: item))
                scheduled[item.id] = item
            } catch { failed += 1 }
        }
        if failed > 0 { Self.log.error("Couldn't schedule \(failed, privacy: .public) reminders") }

        // A reminder already shown for a to-do since completed, deleted or snoozed goes away, as in Things.
        // What agents say is `AgentNotices`' to clear.
        let shown = await center.deliveredNotifications().map(\.request).filter { AgentNotices.todo($0) == nil }.map(\.identifier)
        let snapshot = library.snapshot
        let done = shown.filter { id in
            guard let uuid = UUID(uuidString: id), let t = snapshot.todo(uuid) else { return true }
            return !t.isOpen || wanted[uuid] != nil
        }
        if !done.isEmpty { center.removeDeliveredNotifications(withIdentifiers: done) }

        // Past the system's limit, schedule again once the last pending one has fired, to bring the next ones in.
        refill?.cancel()
        if plan.nextOmitted != nil, let last = plan.items.last?.date {
            refill = Task {
                try? await Task.sleep(for: .seconds(max(1, last.timeIntervalSinceNow + 1)))
                guard !Task.isCancelled else { return }
                self.schedule()
            }
        }
    }

    static func request(for item: ReminderPlan.Item) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = item.title
        if let list = item.list { content.subtitle = list }
        content.sound = .default
        content.categoryIdentifier = Action.category
        // With its time zone, so it still fires at the same moment after travelling to another.
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let parts = calendar.dateComponents([.calendar, .timeZone, .year, .month, .day, .hour, .minute, .second], from: item.date)
        return UNNotificationRequest(identifier: item.id.uuidString, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }

    // MARK: Permission

    func readPermission() async {
        let status = await center.notificationSettings().authorizationStatus
        let p: Permission = switch status {
        case .notDetermined: .notAsked
        case .denied: .denied
        default: .allowed
        }
        if p != permission { permission = p }
    }

    /// Settings › Notifications, at Bureau.
    func openNotificationSettings() {
        #if os(macOS)
        let id = Bundle.main.bundleIdentifier ?? ""
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
            NSWorkspace.shared.open(url)
        }
        #else
        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { UIApplication.shared.open(url) }
        #endif
    }

    // MARK: Notifications arriving

    // On the main actor, not nonisolated: UIKit's completion handler runs where these return, and aborts off the main thread.
    func userNotificationCenter(_ center: UNUserNotificationCenter,
                                willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        // One fired: past the limit, the next can be scheduled now.
        schedule()
        return [.banner, .list, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        guard let id = UUID(uuidString: response.notification.request.identifier) else { return }
        await answer(action, to: id)
    }

    private func answer(_ action: String, to id: UUID) async {
        if let whileResponding { await whileResponding { self.respond(action, to: id) } } else { respond(action, to: id) }
    }

    private func respond(_ action: String, to id: UUID) {
        guard let library else { return }
        switch action {
        case Action.complete: library.complete(id)
        case Action.snoozeQuarterHour: library.snoozeReminder(id, .fifteenMinutes)
        case Action.snoozeTomorrow: library.snoozeReminder(id, .tomorrow)
        case Action.snoozeHour: library.snoozeReminder(id, .hour)
        case Action.snoozeTonight: library.snoozeReminder(id, .tonight)
        case UNNotificationDefaultActionIdentifier:
            guard library.snapshot.todo(id) != nil else { return }
            #if os(macOS)
            NSApp.activate()
            #endif
            revealing = id
        default: break
        }
    }

    /// For the main window that reveals the clicked to-do: takes the request so no other window does.
    func takeReveal() -> UUID? {
        defer { revealing = nil }
        return revealing
    }
}
