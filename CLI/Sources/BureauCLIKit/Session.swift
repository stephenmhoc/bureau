import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Security
import Synchronization

/// Where the CLI keeps things. The environment overrides them for tests.
public struct CLIEnvironment: Sendable {
    public static let defaultKeychainService = "com.merimerimeri.bureau.cli.connection"

    public var keychainService: String
    public var dataDirectory: URL
    public var syncTimeout: Duration

    /// - `BUREAU_CLI_KEYCHAIN_SERVICE`: the Keychain item's service (`--keychain-service` wins over it).
    /// - `BUREAU_CLI_DATA_DIR`: where replicas live, instead of `~/Library/Application Support/Bureau CLI`.
    /// - `BUREAU_CLI_SYNC_TIMEOUT`: seconds to wait for the server per sync (default 10).
    public init(keychainService: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.keychainService = keychainService ?? environment["BUREAU_CLI_KEYCHAIN_SERVICE"].flatMap { $0.isEmpty ? nil : $0 }
            ?? Self.defaultKeychainService
        if let dir = environment["BUREAU_CLI_DATA_DIR"], !dir.isEmpty {
            dataDirectory = URL(filePath: dir, directoryHint: .isDirectory)
        } else {
            dataDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "Bureau CLI", directoryHint: .isDirectory)
        }
        syncTimeout = .seconds(environment["BUREAU_CLI_SYNC_TIMEOUT"].flatMap(Double.init) ?? 10)
    }

    public var keychain: ConnectionKeychain { ConnectionKeychain(service: keychainService) }

    /// One database per server and device name.
    public func replicaURL(_ c: Connection) -> URL {
        dataDirectory.appending(path: "\(c.serverURL.host() ?? "server")-\(c.deviceName).sqlite")
    }

    /// When this replica last synced, kept beside it since the engine's status lives only as long as the process.
    public func stateURL(_ c: Connection) -> URL {
        dataDirectory.appending(path: "\(c.serverURL.host() ?? "server")-\(c.deviceName).state.json")
    }
}

/// How a sync went. Messages are fixed text: never content or credentials.
public enum SyncOutcome: Equatable, Sendable {
    case synced
    case offline(String)
    case unauthorized(String)
    case updateRequired(String)
    case timedOut

    public var ok: Bool { self == .synced }

    /// The warning for stderr, or nil when it synced.
    public var warning: String? {
        switch self {
        case .synced: nil
        case .offline(let m): "offline (\(m))"
        case .unauthorized(let m): m
        case .updateRequired(let m): m
        case .timedOut: "offline (the server didn't answer in time)"
        }
    }

    public var name: String {
        switch self {
        case .synced: "synced"
        case .offline, .timedOut: "offline"
        case .unauthorized: "unauthorized"
        case .updateRequired: "updateRequired"
        }
    }
}

/// The replica, its sync engine and the library, open for one command.
@MainActor
public final class Session {
    public let environment: CLIEnvironment
    public let connection: Connection
    public let store: ReplicaStore
    public let engine: SyncEngine
    public let library: Library

    struct State: Codable { var lastSynced: Date? }

    /// Opens the saved connection's replica. Throws `CLIError.notConnected` when there's none.
    public static func open(_ environment: CLIEnvironment) throws -> Session {
        let saved: Connection?
        do { saved = try environment.keychain.load() } catch ConnectionKeychain.Failure.keychain(errSecInteractionNotAllowed) {
            throw CLIError.failure(Self.keychainNeedsApproval(environment))
        } catch {
            throw CLIError.failure("Couldn't read the connection from the Keychain (\(error)).")
        }
        guard let connection = saved else { throw CLIError.notConnected }
        return try Session(connection, environment: environment)
    }

    /// The Keychain item trusts the build that saved it, and reads never wait on macOS's dialog, so another build
    /// is refused at once.
    public static func keychainNeedsApproval(_ environment: CLIEnvironment) -> String {
        "This build of bureau isn't allowed to read its Keychain item without asking: another build saved it. In Keychain "
            + "Access, open \"\(environment.keychainService)\" and allow this build under Access Control, or delete the item "
            + "and run `bureau connect` again."
    }

    public init(_ connection: Connection, environment: CLIEnvironment) throws {
        self.environment = environment
        self.connection = connection
        let dir = environment.dataDirectory
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            store = try ReplicaStore(path: environment.replicaURL(connection).path, actor: connection.actor, node: connection.nodeID)
        } catch {
            throw CLIError.failure("Couldn't open the local copy (\(error.localizedDescription)).")
        }
        let config = URLSessionConfiguration.ephemeral
        let seconds = Double(environment.syncTimeout.components.seconds) + 1
        config.timeoutIntervalForRequest = seconds
        config.timeoutIntervalForResource = seconds
        var engineConfig = SyncEngine.Configuration()
        engineConfig.watchesNetwork = false
        do {
            engine = SyncEngine(store: store, transport: try connection.client(session: URLSession(configuration: config)),
                                configuration: engineConfig)
        } catch {
            throw CLIError.failure("The saved server key isn't valid. Run `bureau connect` again.")
        }
        library = Library(store: store)
    }

    /// Pushes and pulls once, giving up waiting after the timeout. A pass still running then is left to finish or
    /// die with the process; changes stay in the outbox and go next time.
    public func sync() async -> SyncOutcome {
        let engine = engine
        let timeout = environment.syncTimeout
        let finished = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            let once = Once()
            Task { await engine.syncNow(); if once.claim() { c.resume(returning: true) } }
            Task { try? await Task.sleep(for: timeout); if once.claim() { c.resume(returning: false) } }
        }
        library.reload()
        guard finished else { return .timedOut }
        let status = engine.currentStatus
        switch status.phase {
        case .unauthorized: return .unauthorized(status.lastError ?? "The server didn't accept this device.")
        case .updateRequired: return .updateRequired(status.lastError ?? "The server needs a newer version of Bureau.")
        case .offline: return .offline(status.lastError ?? "Can't reach the server.")
        case .idle, .syncing:
            if let error = status.lastError { return .offline(error) }
            saveState(State(lastSynced: status.lastSynced ?? Date()))
            return .synced
        }
    }

    public var lastSynced: Date? {
        guard let data = try? Data(contentsOf: environment.stateURL(connection)) else { return nil }
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return (try? d.decode(State.self, from: data))?.lastSynced
    }

    private func saveState(_ state: State) {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        guard let data = try? e.encode(state) else { return }
        try? data.write(to: environment.stateURL(connection), options: .atomic)
    }

    public var unsent: Int { (try? store.unconfirmedCount()) ?? 0 }
    public var refused: Int { (try? store.rejected().count) ?? 0 }

    /// Deletes this connection's replica and its state, after closing it.
    public static func deleteData(for connection: Connection, environment: CLIEnvironment) {
        let base = environment.replicaURL(connection).path
        for path in [base, base + "-wal", base + "-shm", environment.stateURL(connection).path] {
            try? FileManager.default.removeItem(atPath: path)
        }
    }
}

/// Lets exactly one of several racing tasks resume a continuation.
final class Once: Sendable {
    private let done = Mutex(false)
    func claim() -> Bool { done.withLock { d in defer { d = true }; return !d } }
}
