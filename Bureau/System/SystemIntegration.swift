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
/// replica is closed to changes whenever the app is in the background with nothing under way: see `hold`.
@MainActor
final class SystemIntegration: ReplicaHost {
    static let refreshTask = "com.merimerimeri.bureau.refresh"
    static let syncTask = "com.merimerimeri.bureau.sync"

    private let app: AppModel
    private let spotlight = SpotlightIndex()
    private let notices: AgentNotices
    private let push: PushRegistration
    private var observers: [any NSObjectProtocol] = []
    private var settling: Task<Void, Never>?
    /// Pieces of work under way that need the replica and keep the app from being suspended.
    private var working = 0
    /// Not `applicationState`, which still says background while the app is on its way to the screen.
    private var onScreen = false
    /// When it last came on screen, or began a sync in the background: one done since has all the server had then.
    private var lookedAt = Date.distantFuture
    /// The sync `updateNotices` last followed.
    private var checkedAsOf: Date?
    /// Something changed since `settle`.
    private var isDirty = true
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "system")

    /// Called from the app's init, which also runs when iOS launches it in the background, before launching ends.
    init(app: AppModel) {
        self.app = app
        notices = AgentNotices(app: app, store: AppGroup.defaults)
        push = PushRegistration(app: app)
        Replica.host = self
        Replica.isLocked = { !UIApplication.shared.isProtectedDataAvailable }
        CrossProcess.observe { [weak self] in self?.changedElsewhere() }
        app.reminders.whileResponding = { [weak self] respond in
            guard let self else { respond(); return }
            let release = self.hold("reminder")
            _ = self.currentLibrary()
            respond()
            await self.catchUp()
            release()
        }
        notices.whileAnswering = { [weak self] isHere, answer in
            guard let self else { return }
            let release = self.hold("answer")
            _ = self.currentLibrary()
            // The push came before the sync that brings the question.
            let isLate = !isHere()
            if isLate, self.onScreen {
                self.app.syncNow()
                for _ in 0..<60 where !isHere() { try? await Task.sleep(for: .milliseconds(200)) }
            } else if isLate { await self.syncAway(.seconds(12)) }
            answer()
            // iOS gives thirty seconds in all.
            await self.catchUp(.seconds(isLate ? 10 : 20))
            release()
        }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.enterForeground() }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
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
        followSync()
        // Once launched. In the background nothing else may stop the sync that opening the replica started.
        Task {
            let release = hold("launch")
            await catchUp()
            release()
        }
    }

    // MARK: Following the library

    /// After every change to the to-dos, whatever made it, and when the library is replaced or disconnected.
    private func follow() {
        withObservationTracking {
            _ = app.library?.snapshot
            _ = app.library?.today
            // The server is told whether it may send notices.
            _ = app.reminders.permission
        } onChange: { [weak self] in
            // The library changes only on the main actor.
            MainActor.assumeIsolated { self?.isDirty = true }
            Task { @MainActor in
                self?.follow()
                self?.settleSoon()
            }
        }
        settleSoon()
    }

    /// A notification a push brought may only be cleared once a sync says that what it's about is over, which can come after
    /// the changes themselves, or without any.
    private func followSync() {
        withObservationTracking { _ = app.syncStatus } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.followSync()
                guard let asOf = self.app.syncStatus.asOf, asOf != self.checkedAsOf, self.app.library != nil else { return }
                self.checkedAsOf = asOf
                await self.updateNotices()
            }
        }
    }

    private func updateNotices() async {
        // What was waiting when I opened Bureau is there to see. What comes while I'm in it is news.
        await notices.update(app.library, synced: app.syncStatus.asOf, says: onScreen ? lookedAt.timeIntervalSinceNow < -10 : UIApplication.shared.applicationState == .background)
    }

    /// Once for a burst of changes, such as typing a title or a sync.
    private func settleSoon() {
        settling?.cancel()
        settling = Task {
            // At once when disconnected: nothing of mine should linger in Spotlight.
            if app.library != nil { try? await Task.sleep(for: .milliseconds(600)) }
            guard !Task.isCancelled else { return }
            settling = nil
            await settle(spotlightNow: false)
        }
    }

    /// Updates everything outside the app to what the library shows now.
    /// - Parameter spotlightNow: rather than when writing pauses, since the app is about to stop.
    private func settle(spotlightNow: Bool = true) async {
        settling?.cancel()
        switch app.state {
        case .ready where app.connection == nil && !Self.sharesSample: return   // the sample library, or a test's
        case .failed: return   // unreadable for now, which isn't the same as disconnected
        default: break
        }
        isDirty = false
        WidgetCenter.shared.reloadAllTimelines()
        let snapshot = app.library?.snapshot
        let isNow = spotlightNow || snapshot == nil
        // First, so the app knows there's something left to do if it goes to the background meanwhile.
        if !isNow { spotlight.updateSoon { [weak self] in self?.app.library?.snapshot } }
        await app.reminders.flush()
        await Badge.update(snapshot)
        await updateNotices()
        await push.refresh()
        if isNow { await spotlight.update(snapshot) }
    }

    private static var sharesSample: Bool {
        #if DEBUG
        SharedSample.exists
        #else
        false
        #endif
    }

    private var badgeChoice = BadgeCount.chosen

    private func badgeChoiceChanged() {
        Task { await push.refresh() }
        guard badgeChoice != .chosen else { return }
        badgeChoice = .chosen
        isDirty = true
        settleSoon()
    }

    /// An extension changed the replica.
    private func changedElsewhere() {
        app.library?.reload()
        // Pictures from the share sheet.
        app.attachments?.kick()
        if onScreen { app.syncNow() }
    }

    // MARK: Changes from intents

    /// The library with what the extensions changed, opened if it couldn't be when iOS launched the app before the
    /// first unlock after a restart.
    func currentLibrary() -> Library? {
        let release = hold("read")
        defer { release() }
        app.reopen()
        app.library?.reload()
        return app.library
    }

    func change<T: Sendable>(_ body: @escaping @MainActor (Library) throws -> T) async throws -> T {
        let release = hold("intent")
        do {
            guard let library = currentLibrary() else { throw ReplicaFailure.notConnected }
            let result = try body(library)
            // The rest needn't hold up Siri's answer or the widget's tick, but the app stays awake for it.
            Task { await catchUp(); release() }
            return result
        } catch {
            release()
            throw error
        }
    }

    /// Brings reminders, the badge and the rest up to date. Off screen it also syncs once, and leaves sync stopped: a
    /// launch in the background starts it like any other.
    private func catchUp(_ limit: Duration = .seconds(20)) async {
        if isDirty || spotlight.isWaiting { await settle() }
        guard !onScreen else { return }
        await syncAway(limit)
        if isDirty { await settle() }
        await pauseIfLast()
        // Again, now that it's known whether images are left.
        if !onScreen, app.hasFilesToSend { scheduleTasks() }
    }

    /// Syncs once off screen, and notes when it began.
    @discardableResult
    private func syncAway(_ limit: Duration) async -> Bool {
        if !onScreen { lookedAt = .now }
        return await app.sync(within: limit)
    }

    /// Stops sync before iOS suspends the app, unless something else under way still needs it.
    private func pauseIfLast() async {
        if !onScreen, working <= 1 { await app.pauseSync() }
    }

    // MARK: Pushes

    func registeredForPush(_ token: Data?) {
        guard let token else { return push.failed() }
        let release = hold("push token")
        Task { await push.registered(token); await pauseIfLast(); release() }
    }

    /// The server says there's something to sync. Returns whether it came.
    func hinted() async -> Bool {
        let release = hold("push")
        defer { release() }
        guard currentLibrary() != nil else { return false }
        if onScreen { app.syncNow(); return true }
        // iOS gives it thirty seconds.
        let synced = await syncAway(.seconds(20))
        // Whether or not anything changed: what's on the lock screen may be about something settled.
        await settle()
        await pauseIfLast()
        return synced
    }

    // MARK: Foreground and background

    /// Opens the replica to changes and keeps the app from being suspended, from now until what it returns is called.
    /// If iOS runs out of patience, the replica closes first; what couldn't be saved then reports so.
    private func hold(_ name: String) -> @MainActor () -> Void {
        working += 1
        ReplicaStore.resumeAll()
        var id = UIBackgroundTaskIdentifier.invalid
        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            Self.log.notice("out of background time")
            if self?.onScreen != true { ReplicaStore.suspendAll() }
            end()
        }
        return { [self] in
            working -= 1
            if working == 0, !onScreen { ReplicaStore.suspendAll() }
            end()
        }
    }

    private func enterForeground() {
        guard !onScreen else { return }
        onScreen = true
        lookedAt = .now
        ReplicaStore.resumeAll()
        app.resumeSync()
        spotlight.updateWaitingPhrases()
        // Whatever couldn't reach the server, or Apple, before.
        Task { await push.refresh() }
    }

    /// Sends what's waiting, brings the widgets up to date and stops, rather than be cut off mid-way.
    private func enterBackground() {
        onScreen = false
        // Before this returns, since iOS may suspend the app straight after.
        let release = hold("leaving")
        // What's typed in an open note is written within half a second, which may not come.
        for screen in app.screens.allObjects { screen.flushEdits() }
        app.library?.saveNotes()
        scheduleTasks()
        Task { await catchUp(); release() }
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
        // Images that didn't go before the app was suspended go as soon as iOS allows.
        sync.earliestBeginDate = app.hasFilesToSend ? nil : .now.addingTimeInterval(4 * 3600)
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
            let release = hold("background sync")
            let synced = await syncAway(limit)
            if isDirty { await settle() }
            await pauseIfLast()
            if !onScreen, app.hasFilesToSend { scheduleTasks() }
            release()
            task.setTaskCompleted(success: synced)
        }
        task.expirationHandler = {
            // Before this returns, so no lock outlives it.
            ReplicaStore.suspendAll()
            work.cancel()
            Task { @MainActor in
                if self.onScreen { ReplicaStore.resumeAll() } else { await self.app.pauseSync() }
            }
        }
    }
}
