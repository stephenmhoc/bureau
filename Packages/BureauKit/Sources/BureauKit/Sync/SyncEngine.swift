#if canImport(Darwin)
import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Network
import os
import Synchronization

/// What the interface shows about sync. Never carries content or credentials.
public struct SyncStatus: Sendable, Equatable {
    public enum Phase: String, Sendable, Equatable {
        /// Up to date, or waiting for the server's next change.
        case idle
        case syncing
        /// The server can't be reached, or failed; the engine retries with backoff.
        case offline
        /// The server refused the device token. The engine stops until `start()` is called again.
        case unauthorized
        /// The server needs a newer Bureau. The engine stops until `start()` is called again.
        case updateRequired
    }

    public var phase: Phase
    public var lastSynced: Date?
    /// All the server had at this time is here: when the last pull that finished began.
    public var asOf: Date?
    /// Changes made on this device that the server hasn't confirmed yet.
    public var unconfirmed: Int
    /// Changes the server refused, kept to show the person.
    public var rejectedCount: Int
    /// A short, human description of the last failure. Never content, tokens or keys.
    public var lastError: String?

    public init(phase: Phase = .idle, lastSynced: Date? = nil, unconfirmed: Int = 0, rejectedCount: Int = 0, lastError: String? = nil) {
        self.phase = phase
        self.lastSynced = lastSynced
        self.unconfirmed = unconfirmed
        self.rejectedCount = rejectedCount
        self.lastError = lastError
    }
}

/// Keeps one replica in step with the server: pushes the outbox, pulls changes, then long-polls for the next change.
///
/// Call `kick()` after every local change. Errors back off exponentially with jitter (1 s to 60 s by default), and a
/// network that comes back retries at once. A refused token or a too-old app stops the loop until `start()`.
public actor SyncEngine {
    public struct Configuration: Sendable {
        /// How long `kick()` waits for more changes before syncing.
        public var debounce: Duration = .milliseconds(250)
        public var minimumBackoff: Duration = .seconds(1)
        public var maximumBackoff: Duration = .seconds(60)
        public var pushBatch = 200
        public var pullPage = 500
        /// Watch the network with `NWPathMonitor` and retry as soon as it comes back.
        public var watchesNetwork = true
        /// Sleeps between retries. Tests replace it to run fast.
        public var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        /// A number in 0...1 for jitter.
        public var random: @Sendable () -> Double = { Double.random(in: 0...1) }
        public var now: @Sendable () -> Date = { Date() }

        public init() {}
    }

    public let store: ReplicaStore
    private let transport: any SyncTransport
    private let configuration: Configuration
    private let broadcaster = StatusBroadcaster()
    private let log = Logger(subsystem: "com.merimerimeri.bureau", category: "sync")

    private var status = SyncStatus()
    /// Bumped by `start()` and by stopping, so a loop from before a restart exits instead of running twice.
    private var generation = 0
    private var running = false
    private var loop: Task<Void, Never>?
    private var waiting: Task<WaitResponse, Error>?
    private var backingOff: Task<Void, Error>?
    private var debouncing: Task<Void, Never>?
    /// The in-flight wait was cancelled on purpose (a local change, or the network came back), not by a failure.
    private var interrupted = false
    /// Local changes arrived since the current push started, so push again before waiting.
    private var dirty = false
    private var failures = 0
    /// The server's `Retry-After` from the last failure, if it sent one: the next backoff waits at least this long.
    private var serverRetryAfter: Duration?
    /// The push and pull in progress. Passes never overlap, or an older pull could move the cursor back.
    private var pass: (id: Int, task: Task<Void, Error>)?
    private var passCount = 0
    private var monitor: NWPathMonitor?
    private var networkUp = true

    public init(store: ReplicaStore, transport: any SyncTransport, configuration: Configuration = Configuration()) {
        self.store = store
        self.transport = transport
        self.configuration = configuration
    }

    // MARK: Status

    /// Every status change, starting with the current one. Each access makes a new stream; it ends when its
    /// consumer stops iterating. Consume it from a `@MainActor` model with `for await status in engine.statusUpdates`.
    public nonisolated var statusUpdates: AsyncStream<SyncStatus> { broadcaster.stream() }

    public nonisolated var currentStatus: SyncStatus { broadcaster.current }

    public var isRunning: Bool { running }

    // MARK: Control

    public func start() {
        guard !running else { return }
        running = true
        generation += 1
        failures = 0
        if status.phase == .unauthorized || status.phase == .updateRequired { status.phase = .idle; status.lastError = nil }
        refreshCounts()
        watchNetwork()
        let generation = generation
        loop = Task { await self.run(generation) }
    }

    /// Stops the loop and waits for a push or pull in progress to finish, so another engine can take over the
    /// replica without two of them syncing it at once.
    public func stop() async {
        halt()
        pass?.task.cancel()
        while let current = pass { _ = await current.task.result; if pass?.id == current.id { pass = nil } }
        if status.phase == .syncing || status.phase == .offline { status.phase = .idle; status.lastError = nil }
        publish()
    }

    /// Call after every local change. Syncs after a short pause, breaking out of a long poll if one is waiting.
    public func kick() {
        refreshCounts()
        publish()
        guard running else { return }
        debouncing?.cancel()
        let delay = configuration.debounce
        debouncing = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self.wake()
        }
    }

    /// Pushes and pulls once, now, whether or not the loop is running. For "Sync Now", and for tests.
    public func syncNow() async {
        do {
            try await syncPass()
            failures = 0
            // The server is back, so the loop needn't sleep out its backoff.
            backingOff?.cancel()
        } catch {
            handle(error)
        }
    }

    // MARK: Refused changes

    /// Changes the server refused, oldest first: which record, what kind of change and why, with their text to show.
    /// `currentStatus.rejectedCount` says when to read this again.
    public nonisolated func rejectedChanges() throws -> [RejectedChange] {
        try store.rejectedChanges()
    }

    /// Forgets refused changes the person has seen.
    public func dismissRejected(_ ids: [UUID]) throws {
        try store.dismissRejected(ids)
        refreshCounts()
        publish()
    }

    /// Sends a refused change again, as a new change, when its `canRetry` says that could work.
    public func retryRejected(_ id: UUID) throws {
        try store.retryRejected(id)
        kick()
    }

    // MARK: Loop

    private func run(_ generation: Int) async {
        log.info("sync started")
        while running, self.generation == generation, !Task.isCancelled {
            do {
                dirty = false
                try await syncPass()
                failures = 0
                guard running, self.generation == generation else { break }
                if dirty { continue }
                try await waitForChange()
            } catch {
                guard running, self.generation == generation, !Task.isCancelled else { break }
                guard handle(error) else { break }
                await backOff()
            }
        }
        log.info("sync loop ended")
    }

    /// Long-polls until the server passes the cursor. Returns early, without an error, when `wake()` or the network
    /// coming back cancels the wait on purpose. The flag that says so belongs to this one wait: it's cleared before
    /// the wait starts and when it ends, so it can never excuse a later failure.
    private func waitForChange() async throws {
        let cursor = try store.cursor()
        let transport = transport
        let wait = Task { try await transport.wait(since: cursor) }
        interrupted = false
        waiting = wait
        defer {
            if waiting == wait { waiting = nil; interrupted = false }
        }
        do {
            _ = try await wait.value
        } catch {
            if waiting == wait, interrupted { return }
            throw error
        }
    }

    /// Wakes the loop out of its long poll, so it pushes now. Not out of a backoff: kicking each keystroke while the
    /// server is down shouldn't hammer it.
    private func wake() {
        dirty = true
        if let waiting { interrupted = true; waiting.cancel() }
    }

    private func backOff() async {
        var delay = Self.backoffDelay(attempt: failures, minimum: configuration.minimumBackoff,
                                      maximum: configuration.maximumBackoff, random: configuration.random())
        if let floor = serverRetryAfter, floor > delay { delay = floor }
        serverRetryAfter = nil
        log.info("retrying in \(delay.seconds, privacy: .private) s")
        let sleep = configuration.sleep
        let task = Task { try await sleep(delay) }
        backingOff = task
        _ = await task.result
        // Stopped and started meanwhile, the loop may be in another backoff by now.
        if backingOff == task { backingOff = nil }
    }

    /// `minimum · 2^(attempt − 1)`, jittered by ±25 %, kept within `minimum...maximum`.
    public static func backoffDelay(attempt: Int, minimum: Duration, maximum: Duration, random: Double) -> Duration {
        let base = minimum.seconds * pow(2, Double(min(max(attempt, 1) - 1, 30)))
        let jittered = min(base, maximum.seconds) * (0.75 + 0.5 * min(max(random, 0), 1))
        return .seconds(min(max(jittered, minimum.seconds), maximum.seconds))
    }

    private func halt() {
        running = false
        generation += 1
        loop?.cancel(); loop = nil
        waiting?.cancel()
        backingOff?.cancel()
        debouncing?.cancel(); debouncing = nil
        monitor?.cancel(); monitor = nil
    }

    // MARK: One pass

    private func syncPass() async throws {
        while let current = pass { _ = await current.task.result }
        passCount += 1
        let id = passCount
        let task = Task { try await self.pushAndPull() }
        pass = (id, task)
        defer { if pass?.id == id { pass = nil } }
        try await task.value
    }

    private func pushAndPull() async throws {
        status.phase = .syncing
        publish()
        // Stopped halfway through finding out what a restored server lost: that's sent back before anything else.
        var lost = try store.isRejoining(), tries = 0, began = configuration.now()
        repeat {
            guard tries < 3 else { throw SyncFailure.resyncLoop }
            tries += 1
            // Restored yet again meanwhile, it's from the start once more.
            if lost, try await pullAll() { continue }
            lost = try await pushAll()
            began = configuration.now()
            if !lost { lost = try await pullAll() }
        } while lost
        status.phase = .idle
        status.asOf = began
        status.lastSynced = configuration.now()
        status.lastError = nil
        refreshCounts()
        publish()
    }

    /// Sends the outbox in batches until nothing in it is unacknowledged. A server that answers only some of a batch
    /// gets the rest again at once; one that answers none of it is a failure, so this can't spin.
    ///
    /// A batch too big for the server, or with a change it can't read, goes again in halves, and a single change it still won't take is refused, so
    /// it can't hold up the rest. Changes refused for a clock that was ahead go again once with the time as it is now.
    ///
    /// Returns true when the server turned out to have been restored from a backup, and to have lost changes seen here: the
    /// next pull starts from zero, and what it lost is then waiting to be pushed.
    private func pushAll() async throws -> Bool {
        var batch = configuration.pushBatch, restamped = false
        while true {
            let request = try store.nextPush(limit: batch), ops = request.ops
            if ops.isEmpty { return false }
            let response: PushResponse
            do {
                response = try await transport.push(request)
            } catch SealedClient.Failure.transport(status: 413) {
                if ops.count > 1 { batch = ops.count / 2; continue }
                response = PushResponse(results: [ops[0].id: .rejected(code: "too_large", reason: "too large")])
            } catch SealedClient.Failure.server(status: 400, error: "bad request body") {
                // A server older than this app can't read a kind of change it doesn't know. The rest must still go.
                if ops.count > 1 { batch = ops.count / 2; continue }
                response = PushResponse(results: [ops[0].id: .rejected(code: "unsupported", reason: "the server can't read it")])
            }
            if let lost = response.lost { return try rejoin(lost) }
            let clockAhead = try store.acknowledge(response.results)
            refreshCounts()
            publish()
            if clockAhead {
                guard !restamped else { throw SyncFailure.clockAhead }
                restamped = true
            }
            guard ops.contains(where: { response.results[$0.id] != nil }) else { throw SyncFailure.unanswered }
        }
    }

    private func rejoin(_ lost: LostHistory) throws -> Bool {
        log.notice("the server was restored from a backup; starting again and sending back what it lost")
        try store.rejoin(lost)
        return true
    }

    /// Pulls every page after the cursor. A cursor older than the server's oldest tombstone starts again from zero.
    /// Returns as `pushAll` does.
    private func pullAll() async throws -> Bool {
        var restarted = false
        while true {
            let request = try store.nextPull(limit: configuration.pullPage), cursor = request.since
            let page = try await transport.pull(request)
            if let lost = page.lost { return try rejoin(lost) }
            if page.resyncRequired {
                guard cursor > 0, !restarted else { throw SyncFailure.resyncLoop }
                log.notice("full resync required")
                try store.resetForResync()
                restarted = true
                continue
            }
            try store.apply(page)
            if !page.more { return false }
        }
    }

    // MARK: Errors

    enum SyncFailure: Error {
        /// The server answered a push without a result for any of its ops.
        case unanswered
        /// The server asked for a resync of a pull that already started from zero.
        case resyncLoop
        /// The server refused changes for this device's clock, twice.
        case clockAhead
    }

    /// Updates the status for a failure. Returns whether to retry.
    @discardableResult
    private func handle(_ error: Error) -> Bool {
        let (phase, message) = Self.classify(error)
        if case SealedClient.Failure.rateLimited(let after) = error {
            // Never sooner than the server asked, and never hammering it while it's limiting us.
            serverRetryAfter = .seconds(min(max(after ?? 0, 1), 3600))
        }
        log.error("sync failed: \(message, privacy: .private)")
        status.phase = phase
        status.lastError = message
        refreshCounts()
        publish()
        switch phase {
        case .unauthorized, .updateRequired:
            halt()
            return false
        default:
            failures += 1
            return true
        }
    }

    /// Sorts a failure into a phase and a short message. Messages are fixed text and numbers only.
    static func classify(_ error: Error) -> (SyncStatus.Phase, String) {
        switch error {
        case SealedClient.Failure.server(let status, _) where status == 401:
            return (.unauthorized, "The server didn't accept this device. Set it up again.")
        case SealedClient.Failure.rateLimited:
            return (.offline, "The server asked Bureau to slow down; it will try again shortly.")
        case SealedClient.Failure.server(let status, _) where status == 426:
            return (.updateRequired, "The server needs a newer version of Bureau.")
        case SealedClient.Failure.server(status: 400, error: "clock skew"), SyncFailure.clockAhead:
            return (.offline, "This device's clock doesn't match the server's. Check its date and time.")
        case SealedClient.Failure.server(let status, _):
            return (.offline, "The server answered with an error (\(status)).")
        case SealedClient.Failure.transport(let status):
            return (.offline, status == 0 ? "Can't reach the server." : "Can't reach the server (\(status)).")
        case SealedClient.Failure.badResponse, is Envelope.Failure:
            return (.offline, "The server's answer couldn't be read.")
        case let error as URLError:
            return (.offline, error.code == .notConnectedToInternet ? "No internet connection." : "Can't reach the server.")
        case SyncFailure.unanswered:
            return (.offline, "The server didn't answer for the changes sent.")
        case SyncFailure.resyncLoop:
            return (.offline, "The server asked to start again from the beginning more than once.")
        case is CancellationError:
            return (.offline, "Sync was interrupted.")
        default:
            return (.offline, "Sync failed.")
        }
    }

    // MARK: Network

    private func watchNetwork() {
        guard configuration.watchesNetwork, monitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            Task { await self?.networkChanged(up: up) }
        }
        monitor.start(queue: DispatchQueue(label: "com.merimerimeri.bureau.sync.network"))
        self.monitor = monitor
    }

    private func networkChanged(up: Bool) {
        defer { networkUp = up }
        guard running, up, !networkUp else { return }
        log.info("network is back; retrying now")
        backingOff?.cancel()
        if let waiting { interrupted = true; waiting.cancel() }
    }

    // MARK: Status plumbing

    private func refreshCounts() {
        if let n = try? store.unconfirmedCount() { status.unconfirmed = n }
        if let n = try? store.rejectedChanges().count { status.rejectedCount = n }
    }

    private func publish() { broadcaster.publish(status) }
}

/// Fans status out to any number of `AsyncStream`s, each starting with the current status.
final class StatusBroadcaster: Sendable {
    private struct State {
        var current = SyncStatus()
        var continuations: [UUID: AsyncStream<SyncStatus>.Continuation] = [:]
    }

    private let state = Mutex(State())

    var current: SyncStatus { state.withLock { $0.current } }

    func stream() -> AsyncStream<SyncStatus> {
        let (stream, continuation) = AsyncStream.makeStream(of: SyncStatus.self, bufferingPolicy: .bufferingNewest(32))
        let id = UUID()
        continuation.onTermination = { [weak self] _ in self?.state.withLock { _ = $0.continuations.removeValue(forKey: id) } }
        let current = state.withLock { state in
            state.continuations[id] = continuation
            return state.current
        }
        continuation.yield(current)
        return stream
    }

    func publish(_ status: SyncStatus) {
        let targets = state.withLock { state -> [AsyncStream<SyncStatus>.Continuation] in
            guard state.current != status else { return [] }
            state.current = status
            return Array(state.continuations.values)
        }
        for c in targets { c.yield(status) }
    }
}

fileprivate extension Duration {
    var seconds: Double { Double(components.seconds) + Double(components.attoseconds) / 1e18 }
}
#endif
