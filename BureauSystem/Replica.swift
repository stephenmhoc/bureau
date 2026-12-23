import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Synchronization
import WidgetKit

/// The to-dos as an intent, a widget or the share extension reaches them, whichever process it runs in.
///
/// In the app they're the open library's. An extension opens the same file in the app group for a moment, changes it
/// through `Library` like everything else, closes it, and tells the app and the widgets. Every change is an op in the
/// shared outbox with a clock from the shared clock, so it makes no difference which process made it.
nonisolated enum Replica {
    /// The app, when this process is the app.
    @MainActor static weak var host: (any ReplicaHost)?

    /// Whether the phone is locked, when whoever holds it may ask Siri anything. Adding works, but nothing that's here is said or
    /// shown. The app sets it.
    @MainActor static var isLocked: @MainActor @Sendable () -> Bool = { false }

    /// The app group, when this build is signed for it. Unsigned test builds aren't, and keep to their own container.
    static let group: String? = {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "BureauAppGroup") as? String, !id.isEmpty,
              FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil else { return nil }
        return id
    }()

    /// The connection, which the extensions need to know whose replica to open and to send what they change. iOS
    /// treats the app group as a Keychain access group, so sharing it needs no other entitlement.
    static let keychain = ConnectionKeychain(service: "com.merimerimeri.bureau.connection", accessGroup: group)

    /// One database per server and device name.
    static func url(_ c: Connection) -> URL { folder.appending(path: "\(c.serverURL.host() ?? "server")-\(c.deviceName).sqlite") }

    static var folder: URL {
        let shared = group.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
        return (shared ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]).appending(path: "Bureau")
    }

    /// Reads the to-dos, with those done since `doneSince`.
    @MainActor static func read<T>(doneSince: Date = .now, _ body: (LibrarySnapshot) throws -> T) throws -> T {
        if let host {
            guard let library = host.currentLibrary() else { throw ReplicaFailure.notConnected }
            return try body(library.snapshot)
        }
        let store = try open().store
        defer { try? store.close() }
        return try body(LibrarySnapshot.open(in: store, doneSince: doneSince))
    }

    /// Changes the to-dos. Throws when the change couldn't be made.
    @MainActor static func change<T: Sendable>(_ body: @escaping @MainActor (Library) throws -> T) async throws -> T {
        if let host { return try await host.change { try checked($0, body) } }
        let (store, connection, _) = try open()
        // Things done lately are in reach, to be undone.
        let library = Library(store: store, doneSince: .now.addingTimeInterval(-86_400))
        defer { try? store.close() }
        let result = try checked(library, body)
        CrossProcess.post()
        WidgetCenter.shared.reloadAllTimelines()
        if let connection { send(connection) }
        return result
    }

    /// Notes to add something to: the ones edited last, or those with the words of `query`.
    @concurrent static func notes(matching query: String) async throws -> [NoteSummary] {
        let store = try open().store
        defer { try? store.close() }
        return try NoteSummary.notes(in: store, matching: query)
    }

    /// Makes a note, or adds to one, with its images and files. For the share extension: the app sends their bytes, the next
    /// time it syncs, since that can take longer than an extension has.
    @MainActor static func add(_ note: NewNote) async throws {
        let (store, connection, url) = try open()
        defer { try? store.close() }
        let library = Library(store: store, doneSince: .now)
        var configuration = AttachmentStore.Configuration()
        configuration.sparesMemory = true
        let files = try AttachmentStore(library: library, folder: AttachmentStore.folder(beside: url), transport: nil, configuration: configuration)
        // Whatever happened, the app should look: what was added may have been taken back.
        defer { CrossProcess.post() }
        try await note.add(to: library, attaching: files)
        if let connection { send(connection) }
    }

    /// Runs `body`, and throws if the library reported that something in it couldn't be saved.
    @MainActor static func checked<T>(_ library: Library, _ body: (Library) throws -> T) throws -> T {
        var failed = false
        let result = try library.reportingErrors(to: { _ in failed = true }) { try body(library) }
        if failed { throw ReplicaFailure.notSaved }
        return result
    }

    private static func open() throws -> (store: ReplicaStore, connection: Connection?, url: URL) {
        // Without the app group there's nothing to share, as in an unsigned build.
        guard group != nil else { throw ReplicaFailure.notConnected }
        #if DEBUG
        if let sample = SharedSample.store() { return (sample, nil, URL(filePath: SharedSample.path)) }
        #endif
        // Unreadable before the first unlock after a restart.
        guard let connection = try? keychain.load() else { throw ReplicaFailure.notConnected }
        let url = url(connection), path = url.path
        // Only the app makes the file.
        guard FileManager.default.fileExists(atPath: path) else { throw ReplicaFailure.notConnected }
        return (try ReplicaStore(path: path, actor: connection.actor, node: connection.nodeID, shared: true), connection, url)
    }

    /// Sends what an extension changed, if there's time before iOS suspends it. Otherwise the app sends it later.
    private static func send(_ connection: Connection) {
        let sending = Mutex<(task: Task<Void, Never>?, expired: Bool)>((nil, false))
        ProcessInfo.processInfo.performExpiringActivity(withReason: "Sending changes") { expired in
            if expired {
                sending.withLock { $0.expired = true; $0.task?.cancel() }
                ReplicaStore.suspendAll()
                return
            }
            let done = DispatchSemaphore(value: 0)
            let task = Task.detached {
                defer { done.signal() }
                let configuration = URLSessionConfiguration.ephemeral
                configuration.timeoutIntervalForRequest = 15
                let session = URLSession(configuration: configuration)
                defer { session.finishTasksAndInvalidate() }
                guard let client = try? connection.client(session: session), !sending.withLock({ $0.expired }),
                      let store = try? ReplicaStore(path: url(connection).path, actor: connection.actor, node: connection.nodeID, shared: true)
                else { return }
                // Out of time while opening it, too late to be suspended with the rest.
                if !sending.withLock({ $0.expired }) { try? await store.sendOutbox(to: client) }
                try? store.close()
            }
            sending.withLock {
                $0.task = task
                if $0.expired { task.cancel() }
            }
            // The activity lasts as long as this block.
            done.wait()
        }
    }
}

/// The app, as an intent running in it sees it.
@MainActor
protocol ReplicaHost: AnyObject {
    /// Its library, with what other processes changed. nil when there's no server.
    func currentLibrary() -> Library?
    /// Makes a change, and stays awake until its reminders, badge and sync have followed.
    func change<T: Sendable>(_ body: @escaping @MainActor (Library) throws -> T) async throws -> T
}

nonisolated enum ReplicaFailure: Error, CustomLocalizedStringResourceConvertible {
    case notConnected, notFound, notSaved, locked

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notConnected: "Open Bureau and connect it to your server first."
        case .notFound: "That’s no longer in Bureau."
        case .notSaved: "Bureau couldn’t save that change."
        case .locked: "Unlock this device first."
        }
    }
}

/// Tells the app that an extension changed the replica: SQLite reports only a process's own changes. The signal
/// carries nothing, and an app that's suspended gets it when it wakes.
nonisolated enum CrossProcess {
    private static var name: CFString { "com.merimerimeri.bureau.replica-changed" as CFString }

    static func post() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name), nil, nil, true)
    }

    @MainActor private static var handler: (@MainActor () -> Void)?

    /// Calls `body` on the main actor whenever another process has changed the replica. One observer per process.
    @MainActor static func observe(_ body: @escaping @MainActor () -> Void) {
        let first = handler == nil
        handler = body
        guard first else { return }
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in CrossProcess.handler?() }
        }, name, nil, .deliverImmediately)
    }
}

#if DEBUG
/// Sample to-dos in the app group, for trying the widgets and the share sheet without a server. The app makes the file
/// when launched with `-BureauSampleShared YES` and removes it when launched with `-BureauSampleShared NO`. In between
/// it's used on every launch, since iOS launches the app without arguments for a widget or a notification.
nonisolated enum SharedSample {
    static var path: String { Replica.folder.appending(path: "sample.sqlite").path }

    static var exists: Bool { Replica.group != nil && FileManager.default.fileExists(atPath: path) }

    static func store() -> ReplicaStore? {
        guard exists else { return nil }
        return try? ReplicaStore(path: path, actor: .user(device: "sample"), node: "sample", shared: true)
    }

    static func remove() {
        for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: path + suffix) }
    }

    static func make() -> ReplicaStore? {
        remove()
        try? FileManager.default.createDirectory(at: Replica.folder, withIntermediateDirectories: true)
        return try? ReplicaStore(path: path, actor: .user(device: "sample"), node: "sample", shared: true)
    }
}
#endif
