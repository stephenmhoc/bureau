import BackgroundTasks
import BureauEngine
import BureauKit
import os
import UIKit
import WidgetKit

/// Keeps what's outside the app in step with it: widgets, Spotlight, the badge, reminders and sync in the background.
/// It's also how intents reach the open library.
///
/// The replica is in the app group, and iOS kills an app it suspends while it holds a lock on a file there. So the
/// replica is closed to changes whenever the app is in the background with nothing under way: see `awake`.
@MainActor
final class SystemIntegration: ReplicaHost {
    static let refreshTask = "com.merimerimeri.bureau.refresh"
    static let syncTask = "com.merimerimeri.bureau.sync"

    private let app: AppModel
    private let spotlight = SpotlightIndex()
    private var observers: [any NSObjectProtocol] = []
    private var settling: Task<Void, Never>?
    /// Pieces of work under way that need the replica and keep the app from being suspended.
    private var working = 0
    private var inBackground = false
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "system")

    var library: Library? { app.library }

    /// Called from the app's init, which also runs when iOS launches it in the background, before launching ends.
    init(app: AppModel) {
        self.app = app
        Replica.host = self
        CrossProcess.observe { [weak self] in self?.changedElsewhere() }
        app.reminders.whileResponding = { [weak self] respond in
            guard let self else { respond(); return }
            await self.awake("reminder") {
                respond()
                await self.catchUp()
            }
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterForeground() }
            },
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterBackground() }
            },
            center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.badgeChoiceChanged() }
            },
        ]
        registerTasks()
        follow()
    }

    // MARK: Following the library

    /// After every change to the to-dos, whatever made it, and when the library is replaced or disconnected.
    private func follow() {
        withObservationTracking {
            _ = app.library?.snapshot
            _ = app.library?.today
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.follow()
                self?.settleSoon()
            }
        }
        settleSoon()
    }

    /// Once for a burst of changes, such as typing a title or a sync.
    private func settleSoon() {
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            await settle()
        }
    }

    /// Updates everything outside the app to what the library shows now.
    private func settle() async {
        settling?.cancel()
        switch app.state {
        case .ready where app.connection == nil && !Self.sharesSample: return   // the sample library, or a test's
        case .failed: return   // unreadable for now, which isn't the same as disconnected
        default: break
        }
        WidgetCenter.shared.reloadAllTimelines()
        let snapshot = app.library?.snapshot
        await app.reminders.flush()
        await Badge.update(snapshot)
        await spotlight.update(snapshot)
    }

    private static var sharesSample: Bool {
        #if DEBUG
        UserDefaults.standard.bool(forKey: "BureauSampleShared")
        #else
        false
        #endif
    }

    private var badgeChoice = BadgeCount.chosen

    private func badgeChoiceChanged() {
        guard badgeChoice != .chosen else { return }
        badgeChoice = .chosen
        settleSoon()
    }

    /// An extension changed the replica.
    private func changedElsewhere() {
        app.library?.reload()
        if !inBackground { app.syncNow() }
    }

    // MARK: Changes from intents

    func change<T: Sendable>(_ body: @escaping @MainActor (Library) throws -> T) async throws -> T {
        let result = try await awake("intent") {
            guard let library = app.library else { throw ReplicaFailure.notConnected }
            library.reload()
            return try body(library)
        }
        // The rest needn't hold up Siri's answer or the widget's tick.
        Task { await awake("intent follow-up") { await catchUp() } }
        return result
    }

    /// Brings reminders, the badge and the rest up to date, and sends the change. On screen, sync is already running.
    private func catchUp() async {
        await settle()
        if inBackground || UIApplication.shared.applicationState == .background { await app.sync(within: .seconds(20)) }
    }

    // MARK: Foreground and background

    /// Runs `work` with the replica open to changes and the app kept from being suspended. If iOS runs out of
    /// patience, the replica closes first; what couldn't be saved then reports so.
    private func awake<T>(_ name: String, _ work: () async throws -> T) async rethrows -> T {
        working += 1
        ReplicaStore.resumeAll()
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask(withName: name) {
            Self.log.notice("out of background time")
            ReplicaStore.suspendAll()
            end()
        }
        defer {
            working -= 1
            if working == 0, UIApplication.shared.applicationState == .background { ReplicaStore.suspendAll() }
            end()
        }
        return try await work()
    }

    private func enterForeground() {
        inBackground = false
        ReplicaStore.resumeAll()
        app.resumeSync()
    }

    /// Sends what's waiting, brings the widgets up to date and stops, rather than be cut off mid-way.
    private func enterBackground() {
        inBackground = true
        scheduleTasks()
        Task {
            await awake("leaving") {
                await app.sync(within: .seconds(15))
                await settle()
                if inBackground { await app.pauseSync() }
            }
        }
    }

    // MARK: Background tasks

    private func registerTasks() {
        for id in [Self.refreshTask, Self.syncTask] {
            let known = BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main) { [weak self] task in
                nonisolated(unsafe) let task = task
                MainActor.assumeIsolated {
                    guard let self else { task.setTaskCompleted(success: false); return }
                    self.run(task)
                }
            }
            if !known { Self.log.error("background task not permitted") }
        }
    }

    /// iOS decides when: a refresh is a short look every so often, a processing task a longer one, usually overnight.
    private func scheduleTasks() {
        guard app.connection != nil else { return }
        let refresh = BGAppRefreshTaskRequest(identifier: Self.refreshTask)
        refresh.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        let sync = BGProcessingTaskRequest(identifier: Self.syncTask)
        sync.requiresNetworkConnectivity = true
        sync.earliestBeginDate = .now.addingTimeInterval(4 * 3600)
        for request in [refresh, sync] {
            // Not available in the simulator, or when Background App Refresh is off.
            do { try BGTaskScheduler.shared.submit(request) } catch {
                Self.log.notice("couldn't schedule background work: \((error as NSError).code, privacy: .public)")
            }
        }
    }

    private func run(_ task: BGTask) {
        scheduleTasks()
        let limit: Duration = task is BGProcessingTask ? .seconds(120) : .seconds(20)
        let work = Task {
            await awake("background sync") {
                await app.sync(within: limit)
                await settle()
            }
            task.setTaskCompleted(success: app.syncStatus.phase == .idle)
        }
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in await self.app.pauseSync() }
        }
    }
}
