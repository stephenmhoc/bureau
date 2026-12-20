import AppKit
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Observation
import os

/// The app's one connection to a Bureau server: the pinned server key and device token from the Keychain, the local
/// replica, its sync engine, and the library the windows show.
@MainActor
@Observable
final class AppModel {
    enum State {
        /// No server yet: Settings asks for a setup link.
        case notConnected
        case ready(Library)
        /// Opening the replica failed. Shows the reason and a way out.
        case failed(String)
    }

    private(set) var state: State = .notConnected
    private(set) var connection: Connection?
    private(set) var syncStatus = SyncStatus(phase: .idle, lastSynced: nil, unconfirmed: 0, rejectedCount: 0, lastError: nil)

    @ObservationIgnored private var engine: SyncEngine?
    /// The replica the current library and engine use. Reconnecting to the same server as the same device keeps it.
    @ObservationIgnored private var store: ReplicaStore?
    /// Stops the engines being replaced, then starts the new one, so two never sync one replica at once.
    @ObservationIgnored private var engineHandoff: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let keychain = ConnectionKeychain()
    /// Delivers the connected library's reminders.
    let reminders = Reminders()
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "app")

    var library: Library? { if case .ready(let l) = state { l } else { nil } }

    init(library: Library? = nil) {
        if let library {
            state = .ready(library)
            // The sample library is in memory and not real: it only notifies with `-BureauSampleNotify YES`.
            if UserDefaults.standard.bool(forKey: "BureauSampleNotify") { reminders.attach(library) }
            return
        }
        do {
            if let saved = try keychain.load() { open(saved) }
        } catch {
            Self.log.error("Couldn't read the saved connection: \(String(describing: error), privacy: .private)")
            state = .failed("Bureau couldn't read its saved connection from the Keychain.")
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.library?.refreshDay()
                if let engine = self?.engine { Task { await engine.kick() } }
            }
        }
    }

    // MARK: Connecting

    /// Connects with a link from `scripts/deploy.sh new-token <device>`. A new link for the server and device already
    /// connected (a new token) keeps this replica's clock node, its database and the windows' library, and swaps only
    /// the sync engine.
    func connect(setupLink: String) throws {
        var connection = try Connection.parse(setupLink: setupLink.trimmingCharacters(in: .whitespacesAndNewlines))
        if let current = self.connection {
            guard current.deviceName == connection.deviceName, current.serverURL == connection.serverURL else {
                throw ConnectError.alreadyConnected
            }
            connection.nodeID = current.nodeID
        }
        try keychain.save(connection)
        if self.connection != nil, let store, let library {
            let engine = SyncEngine(store: store, transport: try connection.client())
            self.connection = connection
            attach(engine, to: library)
        } else {
            open(connection)
        }
    }

    enum ConnectError: LocalizedError {
        case alreadyConnected
        var errorDescription: String? { "Disconnect from the current server first." }
    }

    /// Forgets the server and the token. The replica is deleted too when `eraseLocalData`, so another device name can
    /// start clean; changes not yet sent are lost.
    func disconnect(eraseLocalData: Bool) {
        let old = engine, previous = engineHandoff
        engineHandoff = Task { await previous?.value; await old?.stop() }
        engine = nil
        store = nil
        statusTask?.cancel()
        try? keychain.delete()
        if eraseLocalData, let connection { try? FileManager.default.removeItem(at: Self.replicaURL(connection)) }
        connection = nil
        state = .notConnected
        reminders.detach()
    }

    func syncNow() {
        guard let engine else { return }
        Task { await engine.syncNow() }
    }

    /// After an unauthorized or update-required stop, tries again.
    func restartSync() {
        guard let engine else { return }
        Task { await engine.start() }
    }

    // MARK: Internals

    private func open(_ connection: Connection) {
        do {
            let url = Self.replicaURL(connection)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let store = try ReplicaStore(path: url.path, actor: connection.actor, node: connection.nodeID)
            let engine = SyncEngine(store: store, transport: try connection.client())
            let library = Library(store: store)
            self.connection = connection
            self.store = store
            state = .ready(library)
            attach(engine, to: library)
            reminders.attach(library)
        } catch {
            Self.log.error("Couldn't open the replica: \(String(describing: error), privacy: .private)")
            state = .failed("Bureau couldn't open its database: \(error.localizedDescription)")
        }
    }

    /// Makes `engine` the one that syncs `library`'s replica. The engine it replaces is stopped, and its push or pull
    /// in progress finished, before the new one starts.
    private func attach(_ engine: SyncEngine, to library: Library) {
        let old = self.engine, previous = engineHandoff
        self.engine = engine
        library.onLocalChange = { Task { await engine.kick() } }
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            for await status in engine.statusUpdates {
                self?.syncStatus = status
                if status.phase == .idle, status.lastSynced != nil { self?.library?.reload() }
            }
        }
        engineHandoff = Task {
            await previous?.value
            await old?.stop()
            await engine.start()
        }
    }

    // MARK: Refused changes

    /// Changes the server refused, for Settings. Read again when `syncStatus.rejectedCount` changes.
    func rejectedChanges() -> [RejectedChange] {
        (try? engine?.rejectedChanges()) ?? []
    }

    func dismissRejected(_ ids: [UUID]) {
        guard let engine else { return }
        Task {
            do { try await engine.dismissRejected(ids) } catch {
                Self.log.error("Couldn't dismiss refused changes: \(String(describing: error), privacy: .private)")
            }
        }
    }

    /// Sends a refused change again. Throws when it can't be, for instance because the record is gone.
    func retryRejected(_ id: UUID) async throws {
        guard let engine else { return }
        try await engine.retryRejected(id)
    }

    /// One database per server and device name, in the app's container.
    static func replicaURL(_ c: Connection) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let host = c.serverURL.host() ?? "server"
        return support.appending(path: "Bureau/\(host)-\(c.deviceName).sqlite")
    }
}
