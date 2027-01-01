import BureauClient
import BureauCore
import BureauEngine
@testable import BureauServerKit
import Crypto
import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@Suite struct Blobs {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("bureau-blobs-\(UUID().uuidString)")

    func parts(maxBytes: Int = 100 << 20) throws -> ServerParts {
        let keys = try KeyRing(current: (id: 7, privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation))
        let devices = try DeviceRegistry(Harness.tokens.map { .init(name: $0.key, tokenSHA256: DeviceRegistry.hash(token: $0.value)) })
        return try ServerParts(config: ServerConfig(keys: keys, devices: devices, host: "127.0.0.1", port: 0,
                                                    blobsDirectory: folder.path, maxBlobBytes: maxBytes))
    }

    func run(_ parts: ServerParts, _ body: @Sendable @escaping (URL) async throws -> Void) async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try await buildApplication(parts).test(.live) { try await body(URL(string: "http://localhost:\(try #require($0.port))")!) }
    }

    static func client(_ parts: ServerParts, _ url: URL, _ token: String) -> SealedClient {
        SealedClient(baseURL: url, keyConfig: parts.config.keys.config, token: token)
    }

    /// A note and an attachment to it, synced.
    static func attach(_ blob: Blob.Sealed, size: Int, to note: RecordRef = RecordRef(.note, .v7()), _ store: ReplicaStore, _ client: SealedClient) async throws -> (note: RecordRef, id: UUID) {
        let id = UUID.v7()
        if try store.record(note) == nil {
            try store.perform(.create(["kind": "note", "body": .string(AttachmentLink.markdown(id))]), on: note)
        }
        try store.perform(.create(["owner": .string(note.description), "blob": .string(blob.id), "key": .string(blob.key),
                                   "size": .int(Int64(size)), "mime": "image/png"]), on: RecordRef(.attachment, id))
        try await sync(store, client)
        return (note, id)
    }

    @Test func anImageReachesAnotherDevice() async throws {
        let parts = try parts()
        try await run(parts) { url in
            let mac = try Harness.replica("mac"), macClient = Self.client(parts, url, "token-for-mac")
            let phone = Self.client(parts, url, "token-for-phone")
            let picture = Data((0..<3_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), blob = try Blob.seal(picture)
            let (_, id) = try await Self.attach(blob, size: picture.count, mac, macClient)

            await #expect(throws: SealedClient.Failure.server(status: 404, error: BlobTicketRequest.notUploaded)) {
                try await phone.download(attachment: id)
            }
            try await macClient.upload(blob.ciphertext, for: id)
            try await macClient.upload(blob.ciphertext, for: id)   // a second time is no work
            let got = try await phone.download(attachment: id)
            #expect(try Blob.open(got, id: blob.id, key: blob.key) == picture)

            // What's on disk is the ciphertext, under its own hash, and nothing half-written is left.
            let files = try #require(parts.blobs).files
            #expect(try files.all() == [blob.id: blob.ciphertext.count])
            #expect(try FileManager.default.contentsOfDirectory(atPath: files.directory.appendingPathComponent("partial").path).isEmpty)
        }
    }

    @Test func ticketsAreForOneUseOneWayAndTheRightBytes() async throws {
        let parts = try parts()
        try await run(parts) { url in
            let mac = try Harness.replica("mac"), client = Self.client(parts, url, "token-for-mac")
            let blob = try Blob.seal(Data("picture".utf8))
            let (_, id) = try await Self.attach(blob, size: 7, mac, client)
            let service = try #require(parts.blobs), me = Principal.device(name: "mac", scope: .all)

            func put(_ ticket: String?, _ body: Data) async throws -> Int {
                var r = URLRequest(url: url.appending(path: "b"))
                r.httpMethod = "PUT"
                r.setValue(ticket, forHTTPHeaderField: Wire.Outer.ticketHeader)
                r.httpBody = body
                return (try await URLSession.shared.data(for: r).1 as! HTTPURLResponse).statusCode
            }
            func fetch(_ ticket: String) async throws -> Int {
                var r = URLRequest(url: url.appending(path: "b"))
                r.setValue(ticket, forHTTPHeaderField: Wire.Outer.ticketHeader)
                return (try await URLSession.shared.data(for: r).1 as! HTTPURLResponse).statusCode
            }
            #expect(try await put(nil, blob.ciphertext) == 403)
            #expect(try await put("../../etc/passwd", blob.ciphertext) == 403)

            var other = blob.ciphertext; other[20] ^= 1
            let a = try #require(await service.ticket(for: id, as: me, uploading: true).ticket)
            #expect(try await fetch(a) == 403, "not for fetching")
            #expect(try await put(a, other) == 400, "not those bytes")
            #expect(try await put(a, blob.ciphertext) == 403, "used up")
            let b = try #require(await service.ticket(for: id, as: me, uploading: true).ticket)
            #expect(try await put(b, blob.ciphertext + Data(count: 1)) == 413)
            let late = try #require(await service.ticket(for: id, as: me, uploading: true, now: Date() - 200).ticket)
            #expect(try await put(late, blob.ciphertext) == 403)
            #expect(try service.files.all().isEmpty)
            let c = try #require(await service.ticket(for: id, as: me, uploading: true).ticket)
            #expect(try await put(c, blob.ciphertext) == 201)
            let d = try #require(await service.ticket(for: id, as: me, uploading: false).ticket)
            #expect(try await fetch(d) == 200)
            #expect(try await fetch(d) == 403)
        }
    }

    @Test func onlyWhoMayReadTheNoteGetsItsFiles() async throws {
        let parts = try parts()
        try await run(parts) { url in
            let mac = try Harness.replica("mac"), client = Self.client(parts, url, "token-for-mac")
            let area = UUID.v7(), note = RecordRef(.note, .v7())
            try mac.perform(.create(["title": "Home"]), on: RecordRef(.area, area))
            try mac.perform(.create(["kind": "note", "body": "", "area": .ref(area)]), on: note)
            let blob = try Blob.seal(Data("picture".utf8))
            let (_, id) = try await Self.attach(blob, size: 7, to: note, mac, client)
            try await client.upload(blob.ciphertext, for: id)

            func key(_ name: String, _ permissions: [Permission], _ scope: Scope) throws -> SealedClient {
                Self.client(parts, url, try parts.auth.createAgentKey(CreateAgentKeyRequest(name: name, permissions: permissions, scope: scope)).key)
            }
            let reader = try key("reader", may("read.notes"), Scope(areas: [area]))
            #expect(try await reader.download(attachment: id) == blob.ciphertext)
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "forbidden")) { try await reader.upload(blob.ciphertext, for: id) }
            for nosy in [try key("elsewhere", may("read.notes"), Scope(areas: [.v7()], journal: true, unfiled: true)), try key("todos", may("read.todos"), .all)] {
                for id in [id, UUID.v7()] {   // the same answer as for one that isn't there
                    await #expect(throws: SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord)) { try await nosy.download(attachment: id) }
                }
            }
        }
    }

    @Test func thereIsALimit() async throws {
        let parts = try parts(maxBytes: 1000)
        try await run(parts) { url in
            let mac = try Harness.replica("mac"), client = Self.client(parts, url, "token-for-mac")
            let small = try Blob.seal(Data(count: 700)), more = try Blob.seal(Data(count: 700))
            let (note, first) = try await Self.attach(small, size: 700, mac, client)
            try await client.upload(small.ciphertext, for: first)
            let (_, second) = try await Self.attach(more, size: 700, to: note, mac, client)
            await #expect(throws: SealedClient.Failure.server(status: 507, error: BlobTicketRequest.storageFull)) { try await client.upload(more.ciphertext, for: second) }
        }
    }

    @Test func filesGoOnlyLongAfterTheirNote() async throws {
        let parts = try parts()
        try await run(parts) { url in
            let mac = try Harness.replica("mac"), client = Self.client(parts, url, "token-for-mac")
            let blob = try Blob.seal(Data("picture".utf8))
            let (note, id) = try await Self.attach(blob, size: 7, mac, client)
            try await client.upload(blob.ciphertext, for: id)
            let files = try #require(parts.blobs).files, logger = Logger(label: "test")
            func tidy(_ days: Double) async { await parts.tidy(logger: logger, now: Date() + days * 86400) }

            await tidy(0); await tidy(400)
            #expect(files.size(blob.id) != nil, "still in a note")
            try mac.perform(.delete, on: note)
            try mac.perform(.purge, on: note)
            try await sync(mac, client)
            #expect(try mac.record(RecordRef(.attachment, id))?.purged == true, "the key goes with the note")
            await tidy(400); await tidy(429)
            #expect(files.size(blob.id) != nil, "an offline device may still name it")
            await tidy(431)
            #expect(files.size(blob.id) == nil)
        }
    }
}
