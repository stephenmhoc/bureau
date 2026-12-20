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
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let keychain = ConnectionKeychain()
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "app")

    var library: Library? { if case .ready(let l) = state { l } else { nil } }

    init(library: Library? = nil) {
        if let library {
            state = .ready(library)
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

    /// Connects with a link from `scripts/deploy.sh new-token <device>`.
    func connect(setupLink: String) throws {
        let connection = try Connection.parse(setupLink: setupLink.trimmingCharacters(in: .whitespacesAndNewlines))
        if let current = self.connection, current.deviceName != connection.deviceName || current.serverURL != connection.serverURL {
            throw ConnectError.alreadyConnected
        }
        try keychain.save(connection)
        open(connection)
    }

    enum ConnectError: LocalizedError {
        case alreadyConnected
        var errorDescription: String? { "Disconnect from the current server first." }
    }

    /// Forgets the server and the token. The replica is deleted too when `eraseLocalData`, so another device name can
    /// start clean; changes not yet sent are lost.
    func disconnect(eraseLocalData: Bool) {
        let old = engine
        Task { await old?.stop() }
        engine = nil
        statusTask?.cancel()
        try? keychain.delete()
        if eraseLocalData, let connection { try? FileManager.default.removeItem(at: Self.replicaURL(connection)) }
        connection = nil
        state = .notConnected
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
            library.onLocalChange = { Task { await engine.kick() } }
            self.connection = connection
            self.engine = engine
            state = .ready(library)
            statusTask?.cancel()
            statusTask = Task { [weak self] in
                for await status in engine.statusUpdates {
                    self?.syncStatus = status
                    if status.phase == .idle, status.lastSynced != nil { self?.library?.reload() }
                }
            }
            Task { await engine.start() }
        } catch {
            Self.log.error("Couldn't open the replica: \(String(describing: error), privacy: .private)")
            state = .failed("Bureau couldn't open its database: \(error.localizedDescription)")
        }
    }

    /// One database per server and device name, in the app's container.
    static func replicaURL(_ c: Connection) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let host = c.serverURL.host() ?? "server"
        return support.appending(path: "Bureau/\(host)-\(c.deviceName).sqlite")
    }
}
