import BureauCore
import BureauEngine
import BureauWire
import Crypto
import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore

enum BlobError: Error {
    case notUploaded
    case full
}

/// The encrypted files, `<directory>/<first two digits>/<id>`. Ids are checked before they become a path, and a file
/// appears under its name only once it's whole and its bytes have been found to match that name.
public struct BlobFiles: Sendable {
    public let directory: URL
    private var partial: URL { directory.appendingPathComponent("partial", isDirectory: true) }

    public init(directory: String) throws {
        self.directory = URL(fileURLWithPath: directory, isDirectory: true)
        // Whatever was half-received when the server last stopped.
        try? FileManager.default.removeItem(at: partial)
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
    }

    func path(_ id: String) -> URL? {
        guard Blob.isValidID(id) else { return nil }
        return directory.appendingPathComponent(String(id.prefix(2)), isDirectory: true).appendingPathComponent(id)
    }

    func size(_ id: String) -> Int? {
        guard let path = path(id)?.path, let a = try? FileManager.default.attributesOfItem(atPath: path),
              a[.type] as? FileAttributeType == .typeRegular else { return nil }
        return (a[.size] as? NSNumber)?.intValue
    }

    func newPartial() throws -> URL {
        let url = partial.appendingPathComponent(UUID().uuidString)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw CocoaError(.fileWriteUnknown) }
        return url
    }

    func keep(_ received: URL, as id: String) throws {
        guard let path = path(id) else { throw CocoaError(.fileWriteInvalidFileName) }
        try FileManager.default.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard rename(received.path, path.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    func remove(_ id: String) {
        if let path = path(id) { try? FileManager.default.removeItem(at: path) }
    }

    /// Every blob there is, with its size.
    func all() throws -> [String: Int] {
        var out: [String: Int] = [:]
        for folder in try FileManager.default.contentsOfDirectory(atPath: directory.path) where folder.utf8.count == 2 {
            let path = directory.appendingPathComponent(folder).path
            guard try FileManager.default.attributesOfItem(atPath: path)[.type] as? FileAttributeType == .typeDirectory else { continue }
            for id in try FileManager.default.contentsOfDirectory(atPath: path) {
                if id.hasPrefix(folder), let size = size(id) { out[id] = size }
            }
        }
        return out
    }

    var freeBytes: Int? {
        (try? FileManager.default.attributesOfFileSystem(forPath: directory.path)[.systemFreeSize] as? NSNumber)?.intValue
    }
}

/// Tickets for sending and fetching blobs. A sealed request asks for one, naming an attachment; the server checks the
/// caller as it would for the record. The ticket then stands for exactly those bytes, once, for two minutes.
public actor BlobService {
    /// Never fill the disk the database is on.
    static let minFreeBytes = 1_000_000_000

    struct Ticket {
        let blob: String
        let bytes: Int
        let uploading: Bool
        let expires: Date
    }

    nonisolated let files: BlobFiles
    nonisolated let store: ServerStore
    nonisolated let notifier: SeqNotifier
    let maxBytes: Int
    private var tickets: [String: Ticket] = [:]
    /// Bytes of uploads under way, which the store doesn't count yet.
    private var receiving = 0

    public init(files: BlobFiles, store: ServerStore, notifier: SeqNotifier, maxBytes: Int) {
        self.files = files
        self.store = store
        self.notifier = notifier
        self.maxBytes = maxBytes
    }

    func ticket(for attachment: UUID, as principal: Principal, uploading: Bool, now: Date = Date()) async throws -> BlobTicketResponse {
        let store = store, files = files
        let (grant, held, total) = try await blocking {
            let grant = try store.blobGrant(for: attachment, as: principal, uploading: uploading)
            return (grant, files.size(grant.blob), try store.blobBytes())
        }
        tickets = tickets.filter { $0.value.expires > now }
        if uploading {
            // Already here: sent before and the answer was lost, or another attachment shows the same image.
            var isHere = held == grant.bytes
            if isHere, !grant.stored {
                // Looked at again under the store's lock: a sweep may just have deleted it.
                isHere = try await blocking { try store.blobStored(grant.blob, bytes: grant.bytes) { files.size(grant.blob) == grant.bytes } }
            }
            if isHere {
                return BlobTicketResponse(ticket: nil, blob: grant.blob, bytes: grant.bytes)
            }
            // One ticket to a blob, so asking again and again doesn't use up the room.
            tickets = tickets.filter { !$0.value.uploading || $0.value.blob != grant.blob }
            let promised = receiving + tickets.values.filter(\.uploading).reduce(0) { $0 + $1.bytes }
            guard total + promised + grant.bytes <= maxBytes,
                  (files.freeBytes ?? .max) - promised - grant.bytes >= Self.minFreeBytes else { throw BlobError.full }
        } else if held != grant.bytes {
            throw BlobError.notUploaded
        }
        let ticket = Self.newTicket()
        // Only its hash is kept, like every other secret here.
        tickets[Self.hash(ticket)] = Ticket(blob: grant.blob, bytes: grant.bytes, uploading: uploading, expires: now + Wire.ticketLifetime)
        return BlobTicketResponse(ticket: ticket, blob: grant.blob, bytes: grant.bytes)
    }

    /// Uses a ticket up. nil if there's no such ticket, it's for the other direction, or it has lapsed.
    func redeem(_ ticket: String, uploading: Bool, now: Date = Date()) -> Ticket? {
        let key = Self.hash(ticket)
        guard let t = tickets[key], t.uploading == uploading else { return nil }
        tickets[key] = nil
        guard t.expires > now else { return nil }
        if uploading { receiving += t.bytes }
        return t
    }

    func finishedReceiving(_ t: Ticket) { receiving -= t.bytes }

    /// Takes back one that nothing came to use.
    func drop(_ id: String) async throws {
        let store = store, files = files
        try await blocking { try store.dropBlob(id) { files.remove(id) } }
    }

    /// Keeps a blob the server made itself, within the same limits.
    func add(_ blob: Blob.Sealed, now: Date = Date()) async throws {
        let store = store, files = files, bytes = blob.ciphertext.count
        let total = try await blocking { try store.blobBytes() }
        let promised = receiving + tickets.values.filter { $0.uploading && $0.expires > now }.reduce(0) { $0 + $1.bytes }
        guard total + promised + bytes <= maxBytes, (files.freeBytes ?? .max) - promised - bytes >= Self.minFreeBytes else { throw BlobError.full }
        receiving += bytes
        defer { receiving -= bytes }
        try await blocking {
            let partial = try files.newPartial()
            defer { try? FileManager.default.removeItem(at: partial) }
            let handle = try FileHandle(forWritingTo: partial)
            defer { try? handle.close() }
            try handle.write(contentsOf: blob.ciphertext)
            try handle.synchronize()
            try store.blobStored(blob.id, bytes: bytes, now: now) {
                try files.keep(partial, as: blob.id)
                return true
            }
        }
    }

    private static func newTicket() -> String {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func hash(_ ticket: String) -> String { Blob.hex(SHA256.hash(data: Data(ticket.utf8))) }

    /// Deletes what nothing needs any more. Returns how many files went.
    func sweep(now: Date = Date()) async throws -> Int {
        let store = store, files = files
        let gone = try await blocking { try store.sweepBlobs(files: files.all, size: files.size, now: now, remove: files.remove) }
        // It may have purged attachments, which devices should hear about.
        await notifier.advance(to: try await blocking { try store.currentSeq() })
        return gone
    }
}

extension BlobService {
    /// Adds `PUT` and `GET /b`. Every refusal is bare: there's nothing sealed to answer with.
    nonisolated func register(on router: Router<BureauRequestContext>, limiter: RateLimiter, proxies: TrustedProxies) {
        let fileIO = FileIO()
        let path = RouterPath(stringLiteral: Wire.Outer.blob)
        let header = HTTPField.Name(Wire.Outer.ticketHeader)!

        @Sendable func redeem(_ request: Request, _ context: BureauRequestContext, uploading: Bool) async -> Result<Ticket, Refusal> {
            let ip = await proxies.clientAddress(peer: context.remoteAddress?.ipAddress, forwarded: request.headers[cfConnectingIP])
            if case .limited(let after) = limiter.take("ip/\(ip)") {
                return .failure(Refusal(status: .tooManyRequests, retryAfter: after))
            }
            guard let text = request.headers[header], let ticket = await self.redeem(text, uploading: uploading) else {
                return .failure(Refusal(status: .forbidden))
            }
            return .success(ticket)
        }

        router.put(path) { request, context -> Response in
            switch await redeem(request, context, uploading: true) {
            case .failure(let refusal): return refusal.response
            case .success(let ticket):
                let status: HTTPResponse.Status
                do { status = try await self.receive(request.body, ticket) } catch {
                    await self.finishedReceiving(ticket)
                    throw error
                }
                await self.finishedReceiving(ticket)
                return Response(status: status, headers: [.cacheControl: "no-store"])
            }
        }

        router.get(path) { request, context -> Response in
            switch await redeem(request, context, uploading: false) {
            case .failure(let refusal): return refusal.response
            case .success(let ticket):
                guard let path = self.files.path(ticket.blob), self.files.size(ticket.blob) == ticket.bytes else { return Response(status: .notFound) }
                return Response(status: .ok, headers: [.contentType: Wire.Outer.blobType, .contentLength: String(ticket.bytes), .cacheControl: "no-store"],
                                body: try await fileIO.loadFile(path: path.path, context: context))
            }
        }
    }

    struct Refusal: Error {
        var status: HTTPResponse.Status
        var retryAfter: Int?
        var response: Response {
            var headers: HTTPFields = [.cacheControl: "no-store"]
            if let retryAfter { headers[.retryAfter] = String(retryAfter) }
            return Response(status: status, headers: headers)
        }
    }

    /// Writes the body to disk as it comes, never holding it whole, and keeps it only if it's what the ticket is for.
    nonisolated private func receive(_ body: RequestBody, _ ticket: Ticket) async throws -> HTTPResponse.Status {
        let files = files, store = store
        let partial = try await blocking { try files.newPartial() }
        defer { try? FileManager.default.removeItem(at: partial) }   // moved away by then if it was kept
        let handle = try FileHandle(forWritingTo: partial)
        defer { try? handle.close() }
        var hash = SHA256(), count = 0
        for try await chunk in body {
            count += chunk.readableBytes
            guard count <= ticket.bytes else { return .contentTooLarge }
            let data = Data(chunk.readableBytesView)
            hash.update(data: data)
            try await blocking { try handle.write(contentsOf: data) }
        }
        guard count == ticket.bytes, Blob.hex(hash.finalize()) == ticket.blob else { return .badRequest }
        try await blocking {
            try handle.synchronize()
            try store.blobStored(ticket.blob, bytes: ticket.bytes) {
                try files.keep(partial, as: ticket.blob)
                return true
            }
        }
        return .created
    }
}

extension ServerParts {
    /// The jobs that keep the data tidy. Counts only in the log.
    public func tidy(logger: Logger, now: Date = Date()) async {
        do {
            // First, so an image only an old revision of mine showed can go in its turn.
            let store = store, thinned = try await blocking { try store.compactRevisions(now: now) }
            if thinned > 0 { logger.info("old note revisions compacted", metadata: ["count": "\(thinned)"]) }
            if let blobs {
                let gone = try await blobs.sweep(now: now)
                if gone > 0 { logger.info("unused blobs deleted", metadata: ["count": "\(gone)"]) }
            }
        } catch {
            logger.error("tidying failed", metadata: ["error": "\(type(of: error))"])
        }
    }

    /// Soon after starting, then once a day.
    public func tidyDaily(logger: Logger) async {
        var pause = Duration.seconds(600)
        while (try? await Task.sleep(for: pause)) != nil {
            await tidy(logger: logger)
            pause = .seconds(86_400)
        }
    }
}
