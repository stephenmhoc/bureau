#if canImport(Darwin)
import BureauClient
import BureauCore
import BureauEngine
import CryptoKit
import Foundation
import ImageIO
import Observation

/// Sends and fetches attachments' encrypted bytes. `SealedClient` is the real one.
public protocol AttachmentTransport: Sendable {
    func upload(_ ciphertext: Data, for attachment: UUID) async throws
    func download(attachment: UUID) async throws -> Data
    /// Whether the server has an attachment's bytes, without fetching them.
    func isStored(_ attachment: UUID) async throws -> Bool
}

public extension AttachmentTransport {
    func isStored(_ attachment: UUID) async throws -> Bool {
        do { _ = try await download(attachment: attachment) } catch SealedClient.Failure.server(404, BlobTicketRequest.notUploaded) { return false }
        return true
    }
}

extension SealedClient: AttachmentTransport {}

/// The images and files in notes: adding them, showing them, and getting them to the server and back.
///
/// Adding one works offline. The bytes are encrypted at once and kept in this store's folder; the record syncs like
/// any other, and the bytes follow when the server can be reached, across launches if need be. The folder is also a
/// cache of what's been downloaded, all of it still encrypted: the keys are in the replica.
///
/// Make one per connection, next to its `Library`, and call `start()`.
@MainActor
@Observable
public final class AttachmentStore {
    /// How the bytes of an attachment added here are getting on.
    public enum State: Sendable, Equatable {
        /// Will be sent when the server can be reached.
        case waiting
        case uploading
        /// Won't be sent without `retry(_:)` or a change on the server. The text says why.
        case failed(String)
        /// Nothing left to do: the server has it, or it came from there.
        case stored
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case notAnImage
        case tooLarge
        /// The note, or the attachment, isn't there.
        case missing
        /// The device that added it hasn't sent it yet.
        case notUploadedYet
        case offline
        case serverNeedsUpdate
        case damaged

        public var description: String {
            switch self {
            case .notAnImage: "That isn't an image Bureau can read."
            case .tooLarge: "That's too large. Files can be up to \(Blob.maxPlainBytes >> 20) MB."
            case .missing: "That image isn't there any more."
            case .notUploadedYet: "The device that added this hasn't sent it yet."
            case .offline: "This will load when you're back online."
            case .serverNeedsUpdate: "The server needs an update before it can keep images."
            case .damaged: "This file is damaged."
            }
        }
    }

    public struct Configuration: Sendable {
        /// How much of the folder downloads and sent files may take. What's waiting to be sent never counts.
        public var maxCacheBytes = 500_000_000
        /// In an extension, which has little memory: big pictures are kept smaller.
        public var sparesMemory = false
        /// Between tries, while something waits.
        public var firstRetry = Duration.seconds(2)
        public var lastRetry = Duration.seconds(60)
        /// Before trying again what an older server couldn't take: it may be updated while the app runs.
        public var serverUpdateRetry = Duration.seconds(900)
        public init() {}
    }

    private let library: Library
    @ObservationIgnored private let transport: (any AttachmentTransport)?
    @ObservationIgnored private let files: AttachmentFiles
    @ObservationIgnored private let configuration: Configuration
    /// Only what isn't `stored`.
    private var states: [UUID: State] = [:]
    @ObservationIgnored private var sending: Task<Void, Never>?
    /// The pause between tries, which `kick()` cuts short.
    @ObservationIgnored private var pausing: Task<Void, any Error>?
    @ObservationIgnored private var kicked = false
    /// Those waiting in `flush()`.
    @ObservationIgnored private var flushing: [CheckedContinuation<Void, Never>] = []
    /// What an older server couldn't take, until it's tried again.
    @ObservationIgnored private var retrying: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var fetching: [UUID: Task<Data, any Error>] = [:]
    @ObservationIgnored private let thumbnails = NSCache<NSString, CGImage>()

    /// Where the images and files of a replica are kept, encrypted, beside it.
    public nonisolated static func folder(beside replica: URL) -> URL { replica.deletingPathExtension().appendingPathExtension("files") }

    /// - Parameters:
    ///   - folder: this connection's own, somewhere the system doesn't empty: what's waiting to be sent is only here.
    ///   - transport: nil when there's no server, as with sample data.
    public init(library: Library, folder: URL, transport: (any AttachmentTransport)?, configuration: Configuration = Configuration()) throws {
        self.library = library
        self.transport = transport
        self.configuration = configuration
        files = try AttachmentFiles(folder)
        thumbnails.totalCostLimit = 64 << 20
        for id in files.waiting() { states[id] = .waiting }
    }

    // MARK: Adding

    /// Adds an image to a note, ready to be put in its text. Huge images are made smaller and the place a photo was
    /// taken is removed; otherwise it's kept as it is. Works offline.
    /// - Returns: the attachment, and the Markdown that shows it: insert that in the note.
    public func addImage(_ data: Data, to note: UUID, alt: String = "") async throws -> (attachment: Attachment, markdown: String) {
        let image: ImagePreparation.Prepared
        let sparingly = configuration.sparesMemory
        do { image = try await Self.offMain { try ImagePreparation.prepare(data, sparingly: sparingly) } } catch ImagePreparation.Failure.tooLarge {
            throw Failure.tooLarge
        } catch { throw Failure.notAnImage }
        let added = try await add(image.data, mime: image.mime, size: (image.width, image.height), to: note)
        return (added, AttachmentLink.markdown(added.id, alt: alt))
    }

    /// Adds any other file to a note, exactly as it is. Its name is the link's text.
    public func addFile(_ data: Data, name: String, mime: String, to note: UUID) async throws -> (attachment: Attachment, markdown: String) {
        let added = try await add(data, mime: mime, size: nil, to: note)
        return (added, AttachmentLink.markdown(added.id, alt: name, isImage: false))
    }

    #if DEBUG
    /// Sample data's images, which are here as if they had come from the server.
    /// - Parameter isAway: as if they hadn't come yet.
    /// - Returns: what their record names them by.
    public func keepSample(_ data: Data, isAway: Bool = false) throws -> (blob: String, key: String) {
        let sealed = try Blob.seal(data)
        if !isAway { try files.keep(sealed.ciphertext, as: sealed.id) }
        return (sealed.id, sealed.key)
    }
    #endif

    private func add(_ data: Data, mime: String, size: (Int, Int)?, to note: UUID) async throws -> Attachment {
        guard data.count <= Blob.maxPlainBytes else { throw Failure.tooLarge }
        let sealed = try await Self.offMain { try Blob.seal(data) }
        let files = files, id = UUID.v7()
        try await Self.offMain { try files.keep(sealed.ciphertext, as: sealed.id) }
        var fields: Fields = ["owner": .string(RecordRef(.note, note).description), "blob": .string(sealed.id), "key": .string(sealed.key),
                              "mime": .string(mime), "size": .int(Int64(data.count))]
        if let size { fields["width"] = .int(Int64(size.0)); fields["height"] = .int(Int64(size.1)) }
        return try create(id, fields)
    }

    /// The record, and a mark that its bytes are still to be sent. The mark comes first: without a record it's dropped
    /// at the next launch, but a record without it would never get its bytes.
    private func create(_ id: UUID, _ fields: Fields) throws -> Attachment {
        guard let owner = fields["owner"]?.string.flatMap(Schema.parseRef), let state = try library.store.record(owner), !state.purged
        else { throw Failure.missing }
        try files.setWaiting(id, true)
        let ref = RecordRef(.attachment, id)
        guard library.run({ try library.store.perform(.create(fields), on: ref) }), let made = try library.store.record(ref).flatMap(Attachment.init) else {
            try? files.setWaiting(id, false)
            throw Failure.missing
        }
        states[id] = .waiting
        kick()
        return made
    }

    /// Text on its way into a note, such as a paste, with the images of other notes made this note's own: an image
    /// goes when the note it belongs to is deleted for good. The bytes are shared, not sent again.
    public func adopt(_ text: String, into note: UUID) -> String {
        var swaps: [UUID: UUID] = [:]
        for id in AttachmentLink.ids(in: text) {
            guard let old = attachment(id), old.owner != RecordRef(.note, note) else { continue }
            var fields: Fields = ["owner": .string(RecordRef(.note, note).description), "blob": .string(old.blob), "key": .string(old.key),
                                  "mime": .string(old.mime), "size": .int(Int64(old.size))]
            if let w = old.width, let h = old.height { fields["width"] = .int(Int64(w)); fields["height"] = .int(Int64(h)) }
            let new = UUID.v7()
            if (try? create(new, fields)) != nil { swaps[id] = new }
        }
        return AttachmentLink.replacing(swaps, in: text)
    }

    // MARK: Showing

    /// A picture that isn't in a note yet, small. nil for one that would take more memory than an extension has.
    public nonisolated static func small(_ url: URL, maxPixels: Int) -> CGImage? { ImagePreparation.small(url, side: maxPixels) }

    public func attachment(_ id: UUID) -> Attachment? {
        (try? library.store.record(RecordRef(.attachment, id)))?.flatMap(Attachment.init)
    }

    public func state(of id: UUID) -> State { states[id] ?? .stored }

    /// How many images and files are only on this device so far, those that couldn't be sent and the share sheet's included.
    public var unsent: Int { states.count + files.waiting().count { states[$0] == nil && attachment($0) != nil } }
    /// Whether any of them could go now, or once the server can be reached.
    public var isSending: Bool { states.values.contains { $0 == .waiting || $0 == .uploading } }

    /// The image or file itself, from this device or else from the server.
    public func data(for id: UUID) async throws -> Data {
        guard let a = attachment(id) else { throw Failure.missing }
        let files = files
        let kept = try? await Self.offMain { try Blob.open(files.read(a.blob), id: a.blob, key: a.key) }
        if let kept { return kept }
        if let running = fetching[id] { return try await running.value }
        let running = Task { [transport, configuration] in
            guard let transport else { throw Failure.offline }
            let ciphertext: Data
            do { ciphertext = try await transport.download(attachment: id) } catch { throw Self.failure(error) }
            // The share sheet's too: until they're sent, they're only here.
            takeMarks()
            let keep = Set(states.keys.compactMap { attachment($0)?.blob })
            return try await Self.offMain {
                guard let data = try? Blob.open(ciphertext, id: a.blob, key: a.key) else { throw Failure.damaged }
                try? files.keep(ciphertext, as: a.blob)
                files.trim(to: configuration.maxCacheBytes, keeping: keep)
                return data
            }
        }
        fetching[id] = running
        defer { fetching[id] = nil }
        return try await running.value
    }

    /// Brings the bytes to this device if they aren't here, without opening them.
    public func fetch(_ id: UUID) async throws {
        guard let a = attachment(id) else { throw Failure.missing }
        if !files.has(a.blob) { _ = try await data(for: id) }
    }

    /// A thumbnail that's still in memory.
    public func knownThumbnail(for id: UUID, maxPixels: Int) -> CGImage? { thumbnails.object(forKey: "\(id)/\(maxPixels)" as NSString) }

    /// The image no larger than `maxPixels` on its longest side, the right way up. nil for a file that isn't an image.
    public func thumbnail(for id: UUID, maxPixels: Int) async throws -> CGImage? {
        let key = "\(id)/\(maxPixels)" as NSString
        if let known = thumbnails.object(forKey: key) { return known }
        guard let a = attachment(id) else { throw Failure.missing }
        guard a.isImage else { return nil }
        let data = try await data(for: id)
        let image = try await Self.offMain {
            CGImageSourceCreateWithData(data as CFData, nil).flatMap { ImagePreparation.draw($0, side: maxPixels) }
        }
        if let image { thumbnails.setObject(image, forKey: key, cost: image.bytesPerRow * image.height) }
        return image
    }

    // MARK: Sending

    /// Drops what was deleted for good while the app was closed, and sends what's waiting.
    public func start() {
        // Never a guess: without the records there's no telling what's needed.
        guard let records = try? library.store.records(.attachment) else { return kick() }
        let live = Dictionary(records.compactMap(Attachment.init).map { ($0.id, $0.blob) }) { a, _ in a }
        for id in states.keys where live[id] == nil { forget(id, unlessNew: true) }
        let files = files, limit = configuration.maxCacheBytes
        let used = Set(live.values), keep = Set(states.keys.compactMap { live[$0] })
        Task { try? await Self.offMain { files.removeAll(except: used); files.trim(to: limit, keeping: keep) } }
        kick()
    }

    /// Tries now what's waiting. Call when the network comes back or a sync finishes; otherwise it tries again by
    /// itself, less and less often, up to once a minute.
    public func kick() {
        guard transport != nil else { return }
        checkAfterRestore()
        takeMarks()
        guard states.values.contains(.waiting) else { return }
        // Never restarts what's being sent.
        kicked = true
        pausing?.cancel()
        if sending == nil { sending = Task { await sendAll() } }
    }

    /// Tries once now to send everything that's waiting, and returns when it has. For the time iOS gives an app that's been left.
    public func flush() async {
        kick()
        guard sending != nil else { return }
        await withCheckedContinuation { flushing.append($0) }
    }

    private func flushed() {
        for f in flushing { f.resume() }
        flushing = []
    }

    /// A server restored from a backup may have lost files with the rest, so it's offered all that are here again. It
    /// says so when it has one already.
    private func checkAfterRestore() {
        guard transport != nil, (try? library.store.needsFileCheck()) == true, (try? library.store.isRejoining()) == false,
              let records = try? library.store.records(.attachment) else { return }
        for a in records.compactMap(Attachment.init) where states[a.id] == nil && files.has(a.blob) {
            guard (try? files.setWaiting(a.id, true)) != nil else { return }
            states[a.id] = .waiting
        }
        try? library.store.filesChecked()
    }

    /// What another process added here, as the share sheet does. One whose record isn't there yet is still being added.
    private func takeMarks() {
        for id in files.waiting() where states[id] == nil && attachment(id) != nil { states[id] = .waiting }
    }

    /// Tries again something that failed.
    public func retry(_ id: UUID) {
        guard case .failed = state(of: id) else { return }
        retrying.removeValue(forKey: id)?.cancel()
        states[id] = .waiting
        kick()
    }

    /// Stops sending, such as when the app goes to the background or disconnects. What's waiting stays waiting.
    public func stop() async {
        sending?.cancel()
        await sending?.value
        for (id, timer) in retrying { timer.cancel(); states[id] = .waiting }
        retrying = [:]
    }

    private func sendAll() async {
        defer { sending = nil; flushed() }
        var pause = configuration.firstRetry
        while !Task.isCancelled {
            kicked = false
            for id in states.filter({ $0.value == .waiting }).keys.sorted(by: { $0.uuidString < $1.uuidString }) {
                guard !Task.isCancelled else { return }
                await send(id)
            }
            guard states.values.contains(.waiting) else { return }
            if kicked { pause = configuration.firstRetry; continue }
            flushed()
            let nap = Task { [pause] in try await Task.sleep(for: pause) }
            pausing = nap
            await withTaskCancellationHandler { _ = await nap.result } onCancel: { nap.cancel() }
            pausing = nil
            pause = kicked ? configuration.firstRetry : min(pause * 2, configuration.lastRetry)
        }
    }

    private func send(_ id: UUID) async {
        guard let transport, states[id] == .waiting else { return }
        // Gone, or what it belongs to was deleted for good before it was sent. If they can't be read now, it waits.
        let a: Attachment, owner: RecordState?
        do {
            let record = try library.store.record(RecordRef(.attachment, id))
            // Taken back, when what it came with couldn't be added.
            if record?.deleted == true { return forget(id) }
            guard let found = record.flatMap(Attachment.init) else { return forget(id, unlessNew: true) }
            (a, owner) = (found, try library.store.record(found.owner))
        } catch { return }
        guard let owner, !owner.purged else { return forget(id) }
        states[id] = .uploading
        do {
            let files = files
            guard let ciphertext = try? await Self.offMain({ try files.read(a.blob) }) else {
                // An image from another note that isn't kept here. The server has it, or will once the device it was
                // added on has sent it, or this one has fetched it: until then it waits.
                if try await transport.isStored(id) { return forget(id) }
                guard states[id] == .uploading else { return }
                let others = (try? library.store.records(.attachment)) ?? []
                let isCopy = others.contains { $0.ref.id != id && !$0.purged && $0.fields["blob"]?.string == a.blob }
                states[id] = isCopy ? .waiting : .failed("This isn't on this device any more, and the server doesn't have it yet.")
                return
            }
            try await transport.upload(ciphertext, for: id)
            forget(id)
        } catch {
            guard states[id] == .uploading else { return }
            let next = Self.state(after: error)
            states[id] = next
            if next == .failed(Failure.serverNeedsUpdate.description) { retryLater(id) }
        }
    }

    /// The server may have been updated by then.
    private func retryLater(_ id: UUID) {
        let pause = configuration.serverUpdateRetry
        retrying[id]?.cancel()
        retrying[id] = Task { [weak self] in
            guard (try? await Task.sleep(for: pause)) != nil else { return }
            self?.retry(id)
        }
    }

    /// It needs nothing more sent.
    /// - Parameter unlessNew: keeps the mark of one made in the last hour: another process may be about to make its record.
    private func forget(_ id: UUID, unlessNew: Bool = false) {
        states[id] = nil
        retrying.removeValue(forKey: id)?.cancel()
        if unlessNew, files.marked(id).map({ $0 > Date() - 3600 }) == true { return }
        try? files.setWaiting(id, false)
    }

    private static func state(after error: any Error) -> State {
        switch error {
        case SealedClient.Failure.server(404, HistoryRequest.noRecord):
            // Its record hasn't synced yet.
            return .waiting
        case SealedClient.Failure.server(404, _):
            return .failed(Failure.serverNeedsUpdate.description)
        case SealedClient.Failure.server(507, _):
            return .failed("The server is out of room for images.")
        case SealedClient.Failure.server(let status, _) where (400..<500).contains(status) && ![408, 409, 423, 429].contains(status),
             SealedClient.Failure.transport(let status) where status == 400 || status == 413:
            return .failed("The server didn't accept this file.")
        default:
            return .waiting
        }
    }

    private static func failure(_ error: any Error) -> any Error {
        switch error {
        case SealedClient.Failure.server(404, BlobTicketRequest.notUploaded): Failure.notUploadedYet
        case SealedClient.Failure.server(404, HistoryRequest.noRecord): Failure.missing
        case SealedClient.Failure.server(404, _): Failure.serverNeedsUpdate
        case SealedClient.Failure.badResponse: Failure.damaged
        case is URLError, is SealedClient.Failure: Failure.offline
        default: error
        }
    }

    /// Files, encryption and image work stay off the main thread.
    private static func offMain<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
        try await Task.detached(priority: .userInitiated) { try body() }.value
    }
}

/// The folder: `blobs/<id>` holds ciphertext, and an empty `waiting/<attachment>` marks each one still to be sent.
struct AttachmentFiles: Sendable {
    let blobs: URL
    let waitingFolder: URL

    init(_ folder: URL) throws {
        blobs = folder.appending(path: "blobs", directoryHint: .isDirectory)
        waitingFolder = folder.appending(path: "waiting", directoryHint: .isDirectory)
        for url in [blobs, waitingFolder] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        // The server has them, or soon will.
        var folder = folder, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    func has(_ blob: String) -> Bool { FileManager.default.fileExists(atPath: blobs.appending(path: blob).path) }

    func read(_ blob: String) throws -> Data {
        guard Blob.isValidID(blob) else { throw CocoaError(.fileNoSuchFile) }
        let url = blobs.appending(path: blob)
        let data = try Data(contentsOf: url)
        // Read lately, so the last to be cleared out.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return data
    }

    func keep(_ ciphertext: Data, as blob: String) throws {
        guard Blob.isValidID(blob) else { throw CocoaError(.fileWriteInvalidFileName) }
        try ciphertext.write(to: blobs.appending(path: blob), options: .atomic)
    }

    func waiting() -> [UUID] {
        ((try? FileManager.default.contentsOfDirectory(atPath: waitingFolder.path)) ?? []).compactMap(UUID.init(uuidString:))
    }

    /// When one was marked.
    func marked(_ id: UUID) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: waitingFolder.appending(path: id.uuidString).path))?[.modificationDate] as? Date
    }

    func setWaiting(_ id: UUID, _ waiting: Bool) throws {
        let url = waitingFolder.appending(path: id.uuidString)
        if waiting { try Data().write(to: url) } else { try FileManager.default.removeItem(at: url) }
    }

    /// Leaves anything from the last day alone: `used` may be from before it was added.
    func removeAll(except used: Set<String>) {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: blobs.path)) ?? [] where !used.contains(name) {
            let url = blobs.appending(path: name)
            guard let made = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, made < Date() - 86_400 else { continue }
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Deletes what was read longest ago until the rest fits.
    func trim(to limit: Int, keeping keep: Set<String>) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let all = ((try? FileManager.default.contentsOfDirectory(at: blobs, includingPropertiesForKeys: Array(keys))) ?? [])
            .filter { !keep.contains($0.lastPathComponent) }
            .compactMap { url in (try? url.resourceValues(forKeys: keys)).map { (url, $0.fileSize ?? 0, $0.contentModificationDate ?? .distantPast) } }
            .sorted { $0.2 > $1.2 }
        var total = 0
        for (url, size, _) in all {
            total += size
            if total > limit { try? FileManager.default.removeItem(at: url) }
        }
    }
}
#endif
