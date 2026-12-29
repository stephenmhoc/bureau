import BureauCore
import BureauEngine
import BureauKit
import BureauPublish
import Foundation
import Observation
import os
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where the connection is kept: the Keychain, except in tests.
protocol ConnectionKeeping {
    func load() throws -> Connection?
    func save(_ connection: Connection) throws
    func delete() throws
}

extension ConnectionKeychain: ConnectionKeeping {}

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
    /// The images and files in notes: this connection's, next to its library. Views show and add them through it.
    private(set) var attachments: AttachmentStore? { didSet { publishing.images = attachments } }
    /// Stops the engines being replaced, then starts the new one, so two never sync one replica at once.
    @ObservationIgnored private var engineHandoff: Task<Void, Never>?
    @ObservationIgnored private var statusTask: Task<Void, Never>?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private let keychain: any ConnectionKeeping
    #if os(macOS)
    /// The open windows' models, to save what's being typed in them on quitting.
    @ObservationIgnored let windows = NSHashTable<WindowModel>.weakObjects()

    /// The frontmost main window's, even while Settings has the keyboard, or else one in the Dock. Nil when none is open.
    var frontWindow: WindowModel? {
        let open = windows.allObjects.filter { $0.window?.isVisible ?? false }
        return NSApp.orderedWindows.lazy.compactMap { w in open.first { $0.window === w } }.first
            ?? windows.allObjects.first { $0.window?.isMiniaturized ?? false }
    }

    /// A menu command given with no window open, for the window being opened for it.
    @ObservationIgnored private(set) var pendingCommand: ((WindowModel) -> Void)?

    /// Runs a menu command in the front window, or in a new one from `openWindow`.
    func run(_ command: @escaping (WindowModel) -> Void, openWindow: () -> Void) {
        if let front = frontWindow {
            front.window?.deminiaturize(nil)
            front.window?.makeKeyAndOrderFront(nil)
            command(front)
        } else if library != nil {
            pendingCommand = command
            openWindow()
        }
    }

    func takePendingCommand() -> ((WindowModel) -> Void)? {
        defer { pendingCommand = nil }
        return pendingCommand
    }
    #endif

    /// A `bureau://connect` link opened from outside the app. Anyone can make one, and it holds
    /// a token or a setup code, so nothing acts on it: Settings shows whose server it is, and connects only when the
    /// person says so. Unchecked, so read it with `SetupLink.parse`. Never log it.
    var pendingSetupLink: String?
    #if os(iOS)
    /// How many times the app has come on screen.
    @ObservationIgnored private var visits = 0
    /// The open windows' models, to save what's being typed in them before disconnecting.
    @ObservationIgnored let screens = NSHashTable<ScreenModel>.weakObjects()
    #endif
    /// Delivers the connected library's reminders.
    let reminders = Reminders()
    /// This device's blogs, and the posts on their way to them.
    let publishing: Publishing
    private static let log = Logger(subsystem: "com.merimerimeri.bureau", category: "app")

    var library: Library? { if case .ready(let l) = state { l } else { nil } }
    /// Why the library didn't open.
    var failure: String? { if case .failed(let why) = state { why } else { nil } }

    /// Where this app keeps it: on the iPhone, where its extensions can read it too.
    #if os(iOS)
    nonisolated static var savedConnection: ConnectionKeychain { Replica.keychain }
    #else
    nonisolated static var savedConnection: ConnectionKeychain { ConnectionKeychain() }
    #endif

    init(library: Library? = nil, keychain: any ConnectionKeeping = AppModel.savedConnection) {
        self.keychain = keychain
        // A library that isn't real never reaches a real blog, or the Keychain.
        publishing = library == nil ? Publishing() : .unconnected()
        if let library {
            state = .ready(library)
            // Images added to it last as long as the app does.
            attachments = try? AttachmentStore(library: library, folder: FileManager.default.temporaryDirectory.appending(path: "BureauFiles-" + UUID().uuidString), transport: nil)
            publishing.images = attachments
            publishing.attach(library, outbox: nil)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "BureauSampleData") {
                SampleHandwriting.fill(library, attachments)
                SamplePublishing.fill(publishing, library, attachments)
            }
            // `-BureauSampleFailed YES`: as when the library doesn't open.
            if UserDefaults.standard.bool(forKey: "BureauSampleFailed") { state = .failed("Bureau couldn’t open its database: the disk is full.") }
            #endif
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

    /// Tries again after a failure. On the iPhone, launched in the background before the first unlock, the Keychain and
    /// the database can't be read.
    func reopen() {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "BureauSampleFailed") { return }
        #endif
        if case .failed = state { openSaved() }
    }

    private func openSaved() {
        do {
            if let saved = try keychain.load() { open(saved) } else { state = .notConnected }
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
            // The pinned key is what keeps the network out, so a new token never brings a new key with it.
            guard current.keyConfig == connection.keyConfig else { throw ConnectError.otherKey }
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
                guard !Task.isCancelled else { return }
                self?.registration = .waiting(verification: pending.verification, name: name)
                let connection = try await DeviceRegistration.waitForApproval(pending)
                guard let self, !Task.isCancelled else { return }
                try self.keychain.save(connection)
                #if os(iOS)
                // Opened in the background, the replica could hold a lock when iOS suspends the app, which kills it.
                while UIApplication.shared.applicationState == .background { try await Task.sleep(for: .milliseconds(300)) }
                #endif
                self.registration = nil
                self.open(connection)
            } catch {
                // Cancelled, and maybe another begun since: what became of this one doesn't matter.
                guard let self, !Task.isCancelled else { return }
                self.registration = .failed(Self.describe(registering: error))
            }
        }
    }

    private static func describe(registering error: Error) -> String {
        switch error {
        case let e as DeviceRegistration.Failure: return e.errorDescription ?? "Registration failed."
        case SealedClient.Failure.rateLimited: return "The server is busy. Wait a minute and try again."
        case is SealedClient.Failure: return "The server refused the registration."
        case is ConnectionKeychain.Failure:
            return "It was approved, but Bureau couldn't save the connection on this device. Remove it in Settings › Devices on the other device, then start again."
        default:
            log.error("Registration failed: \(String(describing: error), privacy: .private)")
            return "Couldn't reach the server."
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

    /// Whether Settings › Devices has a server to ask.
    var hasDevices: Bool {
        #if DEBUG
        if connection == nil, library != nil, UserDefaults.standard.bool(forKey: "BureauSampleData") { return true }
        #endif
        return connection != nil
    }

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

    /// Where a note's revisions come from. nil when there's no server.
    var revisionSource: (any RevisionSource)? {
        #if DEBUG
        if connection == nil, let library, UserDefaults.standard.bool(forKey: "BureauSampleData") { return SampleRevisions(library: library) }
        #endif
        return try? connection?.client()
    }

    enum ConnectError: LocalizedError {
        case alreadyConnected
        case otherKey
        case badName
        case notConnected
        var errorDescription: String? {
            switch self {
            case .alreadyConnected: "Disconnect from the current server first."
            case .otherKey: "This link has another key for this server. If you gave the server a new key, disconnect first, keeping the copy here."
            case .badName: "Use lowercase letters, digits and dashes for this device's name."
            case .notConnected: "This device isn't connected."
            }
        }
    }

    /// Forgets the server and the token. The replica is deleted too when `eraseLocalData`, so another device name can
    /// start clean; changes not yet sent are lost. Returns false, changing nothing, when the token can't be removed, or
    /// when the saved connection can't be read and so doesn't say which copy to erase. `disconnectProblem` says which.
    @discardableResult
    func disconnect(eraseLocalData: Bool) -> Bool {
        // What's being typed goes with the rest: kept with the copy, or erased with it.
        saveEdits()
        // Asked of the Keychain when the copy never opened, so it can still be erased.
        var saved = connection
        if saved == nil {
            do { saved = try keychain.load() } catch {
                if eraseLocalData {
                    disconnectProblem = "The Keychain couldn’t be read, so Bureau can’t tell which copy to erase. Try again, or disconnect and keep the copy."
                    return false
                }
            }
        }
        do { try keychain.delete() } catch {
            Self.log.error("Couldn't remove the saved connection: \(String(describing: error), privacy: .private)")
            disconnectProblem = "Its token couldn’t be deleted from the Keychain, so \(thisDevice) is still connected. Try again."
            return false
        }
        #if os(iOS)
        NoteFile.tidy()
        #else
        NoteQuickLook.shared.end()
        if eraseLocalData { AgentRoster.shared.forget() }
        AgentDrafts.shared.forget()
        #endif
        let old = engine, previous = engineHandoff, replica = eraseLocalData ? saved.map(Self.replicaURL) : nil, files = attachments
        attachments = nil
        engineHandoff = Task {
            await previous?.value
            await files?.stop()
            await old?.stop()
            // A sync that was still finishing may have left a journal, with content, after the erase below.
            if let replica, self.store == nil { Self.erase(replica) }
        }
        engine = nil
        // Closed before its files go, or closing later could take the files of a replica made since at the same path.
        if eraseLocalData { try? store?.close() }
        store = nil
        NoteGrid.forget()
        PagePicture.forget()
        statusTask?.cancel()
        syncStatus = SyncStatus(phase: .idle, lastSynced: nil, unconfirmed: 0, rejectedCount: 0, lastError: nil)
        if let replica { Self.erase(replica) }
        if eraseLocalData {
            NightlyDraft.kept = nil
            // Windows still to close would leave where they were.
            library?.notesHere.forgetPlaces()
            library?.notesHere.defaults = nil
            SidebarOrder.shared.forget()
        }
        #if os(iOS)
        if eraseLocalData { DraftBackup.entries = [:] }
        #endif
        connection = nil
        state = .notConnected
        reminders.detach()
        publishing.detach(erase: eraseLocalData)
        if eraseLocalData, let saved { publishing.erase(Self.outboxURL(saved)) }
        return true
    }

    /// Saves what's being typed in every window.
    func saveEdits() {
        #if os(iOS)
        for screen in screens.allObjects { screen.saveEdits() }
        #else
        for window in windows.allObjects { window.saveEdits() }
        NoteEditor.saveAll()
        #endif
        library?.saveNotes()
    }

    static let blogsProblem = "The keys of your blogs couldn’t be deleted from the Keychain, so nothing was disconnected. Try again."
    /// Why `disconnect` last returned false.
    @ObservationIgnored private(set) var disconnectProblem = ""

    /// What disconnecting loses or leaves behind, for the question before it.
    var disconnectWarning: String {
        // Asked of the replica: the engine's count may be from before what was typed last.
        _ = syncStatus
        guard failure == nil, let store, !isPuttingBack, let changes = try? store.unconfirmedCount() + store.rejectedChanges().count else {
            return "Bureau can’t tell whether everything here has reached the server. Erasing loses what hasn’t." + publishing.erasingKeeps
        }
        return SyncStatus.erasingLoses(changes: changes, files: attachments?.unsent ?? 0) + publishing.erasingKeeps
    }

    /// The server was restored from a backup, and what it lost of what's here isn't known yet, or its images and files aren't.
    private var isPuttingBack: Bool {
        guard let store else { return false }
        return (try? store.isRejoining() || store.needsFileCheck()) ?? true
    }

    /// Whether something here could still reach the server, so disconnecting offers to send it first.
    var canSendFirst: Bool {
        _ = syncStatus
        guard failure == nil, let store, syncStatus.phase != .unauthorized, syncStatus.phase != .updateRequired else { return false }
        return isPuttingBack || attachments?.isSending ?? false || (try? store.unconfirmedCount()) ?? 0 > 0
    }

    /// Sends what's waiting, images and files too, giving up after a minute.
    func sendFirst() async {
        guard let engine else { return }
        let files = attachments
        var isLate = false
        let timeout = Task {
            try await Task.sleep(for: .seconds(60))
            isLate = true
            await files?.stop()
            await engine.stop()
        }
        await engine.syncNow()
        if !isLate { await files?.flush() }
        timeout.cancel()
        if isLate, self.engine === engine { await engine.start(); files?.kick() }
        library?.reload()
    }

    private static func erase(_ replica: URL) {
        try? FileManager.default.removeItem(at: AttachmentStore.folder(beside: replica))
        for suffix in ["", "-journal", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: replica.path + suffix) }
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

    /// Pushes and pulls once and sends the images and files that wait, giving up after `limit`. For background time, which
    /// iOS counts. Returns whether it finished.
    @discardableResult
    func sync(within limit: Duration) async -> Bool {
        guard let engine else { return true }
        let last = engine.currentStatus.lastSynced, visit = visits, files = attachments
        // Alongside, on background time of its own.
        publishing.flush()
        var isLate = false
        let timeout = Task {
            try await Task.sleep(for: limit)
            isLate = true
            // Back on screen since, the sync that's running is no longer this one's to stop.
            await stopSync(unlessBackSince: visit)
        }
        await engine.syncNow()
        // The server takes them once it has the records of them.
        if !isLate, visit == visits { await files?.flush() }
        timeout.cancel()
        library?.reload()
        // Rather than when the stream of them gets to it.
        syncStatus = engine.currentStatus
        return engine.currentStatus.lastSynced != last && !hasFilesToSend
    }

    /// Whether images or files wait to be sent, so iOS is asked for time soon.
    var hasFilesToSend: Bool { attachments?.isSending ?? false }

    /// Stops waiting for the server's changes, before iOS suspends the app. Back on screen meanwhile, it goes on.
    func pauseSync() async { await stopSync(unlessBackSince: visits) }

    /// In turn with `resumeSync`, or a stop that began before it could end after it, and leave sync stopped on screen.
    private func stopSync(unlessBackSince visit: Int) async {
        let previous = engineHandoff
        let stopping = Task {
            await previous?.value
            guard visit == visits else { return }
            await attachments?.stop()
            guard visit == visits else { return }
            await engine?.stop()
        }
        engineHandoff = stopping
        await stopping.value
    }

    /// Back on screen: reads what the extensions changed, and syncs at once.
    func resumeSync() {
        visits += 1
        if case .failed = state { reopen(); return }
        library?.reload()
        publishing.reconcile()
        publishing.flush()
        guard let engine, syncStatus.phase != .unauthorized, syncStatus.phase != .updateRequired else { return }
        let previous = engineHandoff
        engineHandoff = Task {
            await previous?.value
            // A loop from before may be backing off, or waiting on a connection iOS has closed.
            await engine.stop()
            guard self.engine === engine else { return }
            await engine.start()
            attachments?.kick()
        }
    }

    /// For tests: whether the loop runs, once what was asked of it is done.
    var isSyncing: Bool { get async { await engineHandoff?.value; return await engine?.isRunning ?? false } }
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
            library.notesHere.defaults = .standard
            SidebarOrder.shared.defaults = .standard
            self.connection = connection
            self.store = store
            state = .ready(library)
            attach(engine, to: library)
            reminders.attach(library)
            publishing.attach(library, outbox: Self.outboxURL(connection))
        } catch {
            Self.log.error("Couldn't open the replica: \(String(describing: error), privacy: .private)")
            state = .failed("Bureau couldn't open its database: \(error.localizedDescription)")
        }
    }

    /// Makes `engine` the one that syncs `library`'s replica. The engine it replaces is stopped, and its push or pull
    /// in progress finished, before the new one starts.
    private func attach(_ engine: SyncEngine, to library: Library) {
        let old = self.engine, previous = engineHandoff, oldFiles = attachments
        self.engine = engine
        if let connection {
            do {
                attachments = try AttachmentStore(library: library, folder: AttachmentStore.folder(beside: Self.replicaURL(connection)), transport: try connection.client())
            } catch {
                Self.log.error("Couldn't open the folder of images: \(String(describing: error), privacy: .private)")
                attachments = nil
            }
        }
        let files = attachments
        library.onLocalChange = { Task { await engine.kick() } }
        library.revisions = revisionSource
        statusTask?.cancel()
        statusTask = Task { [weak self] in
            for await status in engine.statusUpdates {
                self?.syncStatus = status
                if status.phase == .idle, status.lastSynced != nil {
                    self?.library?.reload()
                    self?.library?.retireFolders()
                    self?.publishing.reconcile()
                    // The server takes an image once it has the record of it.
                    self?.attachments?.kick()
                }
            }
        }
        engineHandoff = Task {
            await previous?.value
            await oldFiles?.stop()
            files?.start()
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

    /// The posts waiting to be published, beside the replica on the Mac. On the iPhone it stays in the app's own folder: its
    /// extensions don't publish, and iOS suspends the app without minding a lock there.
    static func outboxURL(_ c: Connection) -> URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appending(path: "Bureau/Outbox/\(replicaURL(c).lastPathComponent)")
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
