import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Observation
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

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

    /// Adding this Mac with a setup code: what to show while it waits for another device's approval.
    enum Registration: Equatable {
        case registering
        /// Registered: the other device must approve it after checking this code.
        case waiting(verification: String, name: String)
        case failed(String)
    }

    private(set) var registration: Registration?
    @ObservationIgnored private var registrationTask: Task<Void, Never>?

    @ObservationIgnored private var engine: SyncEngine?
    /// The replica the current library and engine use. Reconnecting to the same server as the same device keeps it.
    @ObservationIgnored private var store: ReplicaStore?
    /// Stops the engines being replaced, then starts the new one, so two never sync one replica at once.
    @ObservationIgnored private var engineHandoff: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    #if os(iOS)
    @ObservationIgnored private let keychain = Replica.keychain
    #else
    @ObservationIgnored private let keychain = ConnectionKeychain()
    #endif
    /// A `bureau://connect` or `bureau://invite` link opened from outside the app. Anyone can make one, and it holds
    /// a token or a setup code, so nothing acts on it: Settings shows whose server it is, and connects only when the
    /// person says so. Unchecked, so read it with `SetupLink.parse`. Never log it.
    var pendingSetupLink: String?
    #if os(iOS)
    /// How many times the app has come on screen.
    @ObservationIgnored private var visits = 0
    #endif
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
        openSaved()
        #if os(macOS)
        let center = NSWorkspace.shared.notificationCenter, wake = NSWorkspace.didWakeNotification
        #else
        let center = NotificationCenter.default, wake = UIApplication.willEnterForegroundNotification
        #endif
        wakeObserver = center.addObserver(forName: wake, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.library?.refreshDay()
                if let engine = self?.engine { Task { await engine.kick() } }
            }
        }
    }

    private func openSaved() {
        do {
            if let saved = try keychain.load() { open(saved) }
        } catch {
            Self.log.error("Couldn't read the saved connection: \(String(describing: error), privacy: .private)")
            state = .failed("Bureau couldn't read its saved connection from the Keychain.")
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

    /// Connects with any setup link: one with a token connects at once; one with a setup code registers this Mac as
    /// `name` and waits for approval from a device that's already set up.
    func connect(link: String, name: String) throws {
        switch try SetupLink.parse(link) {
        case .connection:
            try connect(setupLink: link)
        case .invitation(let invitation):
            guard connection == nil else { throw ConnectError.alreadyConnected }
            guard DeviceName.isValid(name) else { throw ConnectError.badName }
            register(invitation, name: name)
        }
    }

    private func register(_ invitation: Invitation, name: String) {
        registrationTask?.cancel()
        registration = .registering
        registrationTask = Task { [weak self] in
            do {
                let pending = try await DeviceRegistration.register(invitation, name: name, platform: Self.platform)
                self?.registration = .waiting(verification: pending.verification, name: name)
                let connection = try await DeviceRegistration.waitForApproval(pending)
                guard let self, !Task.isCancelled else { return }
                try self.keychain.save(connection)
                self.registration = nil
                self.open(connection)
            } catch is CancellationError {
            } catch let error as DeviceRegistration.Failure {
                self?.registration = .failed(error.errorDescription ?? "Registration failed.")
            } catch let error as SealedClient.Failure {
                if case .rateLimited = error {
                    self?.registration = .failed("The server is busy. Wait a minute and try again.")
                } else {
                    self?.registration = .failed("The server refused the registration.")
                }
            } catch {
                Self.log.error("Registration failed: \(String(describing: error), privacy: .private)")
                self?.registration = .failed("Couldn't reach the server.")
            }
        }
    }

    func cancelRegistration() {
        registrationTask?.cancel()
        registrationTask = nil
        registration = nil
    }

    /// A name for this Mac the server will accept, from its own name: "Stephen's MacBook Pro" → "stephens-macbook-pro".
    static func suggestedDeviceName() -> String {
        let raw = deviceName.lowercased()
        var out = ""
        for scalar in raw.unicodeScalars {
            if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) { out.unicodeScalars.append(scalar) }
            else if scalar == " " || scalar == "-" || scalar == "_" || scalar == "." { if !out.hasSuffix("-") { out += "-" } }
        }
        let trimmed = String(out.trimmingCharacters(in: CharacterSet(charactersIn: "-")).prefix(40))
        return trimmed.isEmpty ? "device" : trimmed
    }

    private static var deviceName: String {
        #if os(macOS)
        Host.current().localizedName ?? "mac"
        #else
        UIDevice.current.name
        #endif
    }

    /// What this device registers as.
    #if os(macOS)
    private static let platform = DevicePlatform.mac
    #else
    private static let platform = DevicePlatform.iphone
    #endif

    /// A client with this Mac's token, for the Devices pane.
    func adminClient() throws -> SealedClient {
        guard let connection else { throw ConnectError.notConnected }
        return try connection.client()
    }

    /// Asks the server for a record's History. nil when there's no server.
    var historyFetch: HistoryModel.Fetch? {
        #if DEBUG
        if connection == nil, let library, UserDefaults.standard.bool(forKey: "BureauSampleData") { return SampleData.history(of: library) }
        #endif
        guard let client = try? connection?.client() else { return nil }
        return { try await client.history($0) }
    }

    enum ConnectError: LocalizedError {
        case alreadyConnected
        case badName
        case notConnected
        var errorDescription: String? {
            switch self {
            case .alreadyConnected: "Disconnect from the current server first."
            case .badName: "Use lowercase letters, digits and dashes for this device's name."
            case .notConnected: "This device isn't connected."
            }
        }
    }

    /// Forgets the server and the token. The replica is deleted too when `eraseLocalData`, so another device name can
    /// start clean; changes not yet sent are lost.
    func disconnect(eraseLocalData: Bool) {
        let old = engine, previous = engineHandoff
        engineHandoff = Task { await previous?.value; await old?.stop() }
        engine = nil
        // Closed before its files go, or closing later could take the files of a replica made since at the same path.
        if eraseLocalData { try? store?.close() }
        store = nil
        statusTask?.cancel()
        try? keychain.delete()
        if eraseLocalData, let connection {
            let url = Self.replicaURL(connection)
            // With the files SQLite keeps beside it, which hold content too.
            for suffix in ["", "-wal", "-shm", "-journal"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
        }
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

    #if os(iOS)
    // MARK: In the background

    /// Pushes and pulls once, giving up after `limit`. For background time, which iOS counts. Returns whether it finished.
    @discardableResult
    func sync(within limit: Duration) async -> Bool {
        guard let engine else { return true }
        let last = engine.currentStatus.lastSynced, visit = visits
        let timeout = Task {
            try await Task.sleep(for: limit)
            // Back on screen since, the sync that's running is no longer this one's to stop.
            if visit == visits { await engine.stop() }
        }
        await engine.syncNow()
        timeout.cancel()
        library?.reload()
        return engine.currentStatus.lastSynced != last
    }

    /// Stops waiting for the server's changes, before iOS suspends the app.
    func pauseSync() async { await engine?.stop() }

    /// Tries again if the replica couldn't be opened: launched in the background before the first unlock, the Keychain
    /// and the database can't be read.
    func reopen() { if case .failed = state { openSaved() } }

    /// Back on screen: reads what the extensions changed, and syncs at once.
    func resumeSync() {
        visits += 1
        if case .failed = state { reopen(); return }
        library?.reload()
        guard let engine, syncStatus.phase != .unauthorized, syncStatus.phase != .updateRequired else { return }
        let previous = engineHandoff
        engineHandoff = Task {
            await previous?.value
            // A loop from before may be backing off, or waiting on a connection iOS has closed.
            await engine.stop()
            guard self.engine === engine else { return }
            await engine.start()
        }
    }
    #endif

    // MARK: Internals

    private func open(_ connection: Connection) {
        do {
            let url = Self.replicaURL(connection)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(iOS)
            let store = try ReplicaStore(path: url.path, actor: connection.actor, node: connection.nodeID, shared: true)
            #else
            let store = try ReplicaStore(path: url.path, actor: connection.actor, node: connection.nodeID)
            #endif
            let engine = SyncEngine(store: store, transport: try connection.client())
            let library = Library(store: store)
            // Where Logbook logging got to, so Daily and Manually keep checked rows across launches.
            library.logbookDefaults = .standard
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
        #if os(iOS)
        // Shared with the widgets and the share extension.
        return Replica.url(c)
        #else
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let host = c.serverURL.host() ?? "server"
        return support.appending(path: "Bureau/\(host)-\(c.deviceName).sqlite")
        #endif
    }
}
