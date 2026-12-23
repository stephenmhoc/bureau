import BureauClient
import BureauCore
import BureauEngine
import CoreGraphics
import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers
@testable import BureauKit

/// The server's side of attachments, in this process.
final class LocalBlobs: AttachmentTransport {
    struct State { var blobs: [UUID: Data] = [:]; var failure: (any Error)?; var uploads = 0 }
    let state = Mutex(State())
    func fail(_ error: (any Error)?) { state.withLock { $0.failure = error } }

    func upload(_ ciphertext: Data, for attachment: UUID) async throws {
        try state.withLock { s in
            if let f = s.failure { throw f }
            s.uploads += 1
            s.blobs[attachment] = ciphertext
        }
    }
    func download(attachment: UUID) async throws -> Data {
        try state.withLock { s in
            if let f = s.failure { throw f }
            guard let data = s.blobs[attachment] else { throw SealedClient.Failure.server(status: 404, error: BlobTicketRequest.notUploaded) }
            return data
        }
    }
}

/// A picture `width` across; photos carry where they were taken.
func picture(_ width: Int, _ height: Int, _ type: UTType, location: Bool = false, orientation: Int = 1) -> Data {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height / 2))
    let out = NSMutableData(), destination = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)!
    var properties: [CFString: Any] = [kCGImagePropertyOrientation: orientation]
    if location {
        properties[kCGImagePropertyGPSDictionary] = [kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
                                                     kCGImagePropertyGPSLongitude: 45.5, kCGImagePropertyGPSLongitudeRef: "E"]
        properties[kCGImagePropertyIPTCDictionary] = [kCGImagePropertyIPTCCity: "Somewhere"]
    }
    CGImageDestinationAddImage(destination, context.makeImage()!, properties as CFDictionary)
    CGImageDestinationFinalize(destination)
    return out as Data
}

@Suite @MainActor struct Attachments {
    let folder = FileManager.default.temporaryDirectory.appending(path: "attachments-\(UUID().uuidString)")
    let server = LocalBlobs()
    let library: Library
    let note: UUID

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "mac"), node: "mac"))
        note = try #require(library.addNote("Trip"))
    }

    func open(_ configure: (inout AttachmentStore.Configuration) -> Void = { _ in }) throws -> AttachmentStore {
        var c = AttachmentStore.Configuration()
        c.firstRetry = .milliseconds(5)
        c.lastRetry = .milliseconds(20)
        configure(&c)
        return try AttachmentStore(library: library, folder: folder, transport: server, configuration: c)
    }

    @Test(arguments: [UTType.jpeg, .heic, .png, .tiff])
    func photosLoseTheirLocation(type: UTType) throws {
        let photo = picture(400, 300, type, location: true, orientation: type == .png ? 1 : 6)
        #expect(ImagePreparation.hasLocation(try #require(CGImageSourceCreateWithData(photo as CFData, nil))))
        let p = try ImagePreparation.prepare(photo)
        let source = try #require(CGImageSourceCreateWithData(p.data as CFData, nil))
        #expect(!ImagePreparation.hasLocation(source))
        #expect(p.data.range(of: Data("Somewhere".utf8)) == nil)
        #expect(p.mime == (type == .tiff ? "image/jpeg" : type.preferredMIMEType))
        #expect(type == .png ? (p.width, p.height) == (400, 300) : (p.width, p.height) == (300, 400), "as it's shown")
        #expect(try #require(ImagePreparation.dimensions(source)) == (p.width, p.height))
    }

    @Test func onlyHugeImagesAreMadeSmaller() throws {
        let plain = picture(800, 600, .png)
        #expect(try ImagePreparation.prepare(plain).data == plain)
        let huge = try ImagePreparation.prepare(picture(6000, 3000, .jpeg))
        #expect(huge.width == 4096 && huge.height == 2048 && huge.mime == "image/jpeg")
        let spared = try ImagePreparation.prepare(picture(6000, 3000, .jpeg), sparingly: true)
        #expect(spared.width == 3000 && spared.height == 1500, "at half its size, which takes little memory")
        #expect(try ImagePreparation.prepare(plain, sparingly: true).data == plain)
        #expect(throws: ImagePreparation.Failure.notAnImage) { try ImagePreparation.prepare(Data("hello".utf8)) }
    }

    /// A few megabytes can hold one that takes more memory than there is.
    @Test func aPictureTooLargeToDrawIsNotDrawn() throws {
        for (w, h) in [(8064, 6048), (16_320, 12_240), (16_382, 3628)] { #expect(ImagePreparation.canDraw(w, h, inParts: true, sparingly: true), "a phone's photo or panorama, \(w) by \(h)") }
        #expect(!ImagePreparation.canDraw(30_000, 30_000, inParts: true, sparingly: false) && !ImagePreparation.canDraw(.max, 2, inParts: true, sparingly: false))
        #expect(ImagePreparation.canDraw(8000, 6000, inParts: false, sparingly: false) && !ImagePreparation.canDraw(16_000, 12_000, inParts: false, sparingly: false))
        // A GIF is whole in memory before it's small.
        let gif = try busyGIF(5000, 2500), url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: url) }
        try gif.write(to: url)
        #expect(ImagePreparation.dimensions(try #require(CGImageSourceCreateWithData(gif as CFData, nil)))?.width == 5000 && AttachmentStore.small(url, maxPixels: 200) == nil)
        #expect(throws: ImagePreparation.Failure.notAnImage, "kept as a file instead") { try ImagePreparation.prepare(gif, sparingly: true) }
        #expect(try ImagePreparation.prepare(gif).width == 4096)
        let photo = picture(12_000, 2000, .jpeg)
        try photo.write(to: url)
        #expect(AttachmentStore.small(url, maxPixels: 200)?.width == 200)
        #expect(try ImagePreparation.prepare(photo, sparingly: true).width == 3000)
    }

    /// Not all one colour: ImageIO won't open a GIF that's far smaller than its picture.
    private func busyGIF(_ width: Int, _ height: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: width * height)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        let image = try #require(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: [],
                                         provider: CGDataProvider(data: Data(bytes) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        return try #require(ImagePreparation.encode(image, as: .gif))
    }

    /// Leaving the app: what waits goes in the time there is, and if it can't, that's known at once.
    @Test func flushingSendsWhatWaitsAndReturns() async throws {
        server.fail(URLError(.notConnectedToInternet))
        let store = try open { $0.firstRetry = .seconds(600); $0.lastRetry = .seconds(600) }
        for _ in 0..<3 { _ = try await store.addImage(picture(30, 20, .png), to: note) }
        await store.flush()
        #expect(store.isSending && store.unsent == 3)
        server.fail(nil)
        await store.flush()
        #expect(!store.isSending && store.unsent == 0 && server.state.withLock { $0.blobs.count } == 3)
        await store.flush()   // nothing to do
        // One that can't go is still only here.
        server.fail(SealedClient.Failure.server(status: 507, error: nil))
        _ = try await store.addImage(picture(30, 20, .png), to: note)
        await store.flush()
        #expect(!store.isSending && store.unsent == 1)
        await store.stop()
    }

    /// The server was restored from a backup, maybe without the files too.
    @Test func filesAreOfferedAgainAfterARestore() async throws {
        let store = try open()
        let id = try await store.addImage(picture(30, 20, .png), to: note).attachment.id
        await store.flush()
        server.state.withLock { $0.blobs = [:] }
        store.kick()
        #expect(store.unsent == 0)
        try library.store.rejoin(LostHistory())
        store.kick()
        #expect(store.unsent == 0, "not before it's known what the server has")
        try library.store.apply(PullResponse(records: [], cursor: 5, more: false))
        await store.flush()
        #expect(server.state.withLock { $0.blobs[id] != nil } && store.unsent == 0)
        #expect(try !library.store.needsFileCheck())
    }

    /// The share sheet, which has the same folder and can't send, while the app is open.
    @Test func whatAnotherProcessAddsIsSentToo() async throws {
        let app = try open()
        app.start()
        let theirs = try AttachmentStore(library: library, folder: folder, transport: nil)
        let id = try await theirs.addImage(picture(300, 200, .png), to: note).attachment.id
        #expect(app.state(of: id) == .stored, "not known yet")
        #expect(app.unsent == 1, "but only here, as disconnecting has to say")
        app.kick()   // as after every sync
        for _ in 0..<200 where app.isSending { try await Task.sleep(for: .milliseconds(5)) }
        #expect(server.state.withLock { $0.blobs[id] } != nil && app.state(of: id) == .stored)
        // Marked, with its record still on the way.
        let files = try AttachmentFiles(folder), coming = UUID.v7()
        try files.setWaiting(coming, true)
        app.kick()
        let next = try open()
        next.start()
        try await Task.sleep(for: .milliseconds(50))
        #expect(files.waiting() == [coming], "left for whoever is adding it")
        try FileManager.default.setAttributes([.modificationDate: Date() - 7200], ofItemAtPath: files.waitingFolder.appending(path: coming.uuidString).path)
        try open().start()
        #expect(files.waiting().isEmpty)
    }

    @Test func addedOfflineItIsSentLaterEvenAfterARestart() async throws {
        server.fail(URLError(.notConnectedToInternet))
        let image = picture(300, 200, .png)
        var id = UUID()
        do {
            let store = try open()
            let added = try await store.addImage(image, to: note, alt: "A [map]")
            id = added.attachment.id
            #expect(added.markdown == "![A map](bureau://attachment/\(id.uuidString.lowercased()))")
            #expect(added.attachment.width == 300 && added.attachment.size == image.count)
            #expect(try await store.data(for: id) == image, "shown at once")
            #expect(store.isSending)
            await store.stop()
            #expect(store.state(of: id) == .waiting)
        }
        let store = try open()
        #expect(store.state(of: id) == .waiting)
        store.start()
        try await Task.sleep(for: .milliseconds(30))
        server.fail(nil)
        try await syncEventually("the upload") { store.state(of: id) == .stored }
        // Only ciphertext left the device, or is on its disk.
        let sent = try #require(server.state.withLock { $0.blobs[id] })
        #expect(sent.range(of: image.prefix(64)) == nil && sent.count == image.count + Blob.overhead)
        let again = try open()
        #expect(again.state(of: id) == .stored && !again.isSending)
        let small = try #require(try await again.thumbnail(for: id, maxPixels: 60))
        #expect(small.width == 60 && small.height == 40)
    }

    @Test func failuresSayWhyAndCanBeRetried() async throws {
        server.fail(SealedClient.Failure.server(status: 507, error: BlobTicketRequest.storageFull))
        let store = try open()
        let id = try await store.addImage(picture(30, 20, .png), to: note).attachment.id
        try await syncEventually("the refusal") { store.state(of: id) == .failed("The server is out of room for images.") }
        server.fail(nil)
        store.retry(id)
        try await syncEventually("the upload") { store.state(of: id) == .stored }
        // An older server has no such route; one that hasn't had the record yet will.
        server.fail(SealedClient.Failure.server(status: 404, error: "not found"))
        let old = try await store.addImage(picture(30, 21, .png), to: note).attachment.id
        try await syncEventually("the refusal") { if case .failed = store.state(of: old) { true } else { false } }
        server.fail(SealedClient.Failure.server(status: 404, error: HistoryRequest.noRecord))
        let early = try await store.addImage(picture(30, 22, .png), to: note).attachment.id
        try await Task.sleep(for: .milliseconds(40))
        #expect([.waiting, .uploading].contains(store.state(of: early)))
        await store.stop()
        await #expect(throws: AttachmentStore.Failure.missing) { try await store.addImage(picture(30, 20, .png), to: UUID()) }
    }

    @Test func downloadsAreCheckedKeptAndClearedOut() async throws {
        let store = try open()
        var ids: [UUID] = []
        for i in 0..<3 {
            let id = try await store.addFile(Data(repeating: UInt8(i), count: 10_000), name: "f\(i)", mime: "application/pdf", to: note).attachment.id
            ids.append(id)
            try await syncEventually("upload \(i)") { store.state(of: id) == .stored }
        }
        let other = try AttachmentStore(library: library, folder: folder.appending(path: "other"), transport: server,
                                        configuration: { var c = AttachmentStore.Configuration(); c.maxCacheBytes = 25_000; return c }())
        for (i, id) in ids.enumerated() { #expect(try await other.data(for: id) == Data(repeating: UInt8(i), count: 10_000)) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "other/blobs").path).count == 2)
        // Nobody can pass off other bytes, not even the server.
        server.state.withLock { $0.blobs[ids[0]] = $0.blobs[ids[1]] }
        let strict = try AttachmentStore(library: library, folder: folder.appending(path: "strict"), transport: server)
        await #expect(throws: AttachmentStore.Failure.damaged) { try await strict.data(for: ids[0]) }
        server.fail(URLError(.notConnectedToInternet))
        await #expect(throws: AttachmentStore.Failure.offline) { try await strict.data(for: ids[1]) }
    }

    @Test func aLostFileIsNeverCalledSent() async throws {
        server.fail(URLError(.notConnectedToInternet))
        let store = try open(), made = try await store.addImage(picture(30, 20, .png), to: note).attachment
        // Starting again tidies the folder, but not what was only just added.
        store.start()
        try await Task.sleep(for: .milliseconds(50))
        let file = folder.appending(path: "blobs/\(made.blob)")
        #expect(FileManager.default.fileExists(atPath: file.path))
        // Not while a retry has it read already, which would then be sent.
        await store.stop()
        try FileManager.default.removeItem(at: file)
        server.fail(nil)
        store.kick()
        try await syncEventually("the failure") { if case .failed = store.state(of: made.id) { true } else { false } }
        #expect(try AttachmentFiles(folder).waiting() == [made.id])
    }

    @Test func aPastedImageBecomesTheNotesOwn() async throws {
        let store = try open()
        let first = try await store.addImage(picture(30, 20, .png), to: note)
        try await syncEventually("the upload") { store.state(of: first.attachment.id) == .stored }
        let second = try #require(library.addNote("Copy"))
        let text = store.adopt("See \(first.markdown)", into: second)
        let id = try #require(AttachmentLink.ids(in: text).first)
        #expect(id != first.attachment.id && store.attachment(id)?.owner == RecordRef(.note, second))
        #expect(try await store.data(for: id) == store.data(for: first.attachment.id))
        #expect(store.adopt(text, into: second) == text)
    }

    /// Copied from another note while its picture was still on the device it was added on.
    @Test func aPastedImageThatIsNowhereYetWaitsForIt() async throws {
        let store = try open(), blob = try Blob.seal(picture(30, 20, .png)), theirs = RecordRef(.attachment, .v7())
        try library.store.perform(.create(["owner": .string(RecordRef(.note, note).description), "blob": .string(blob.id), "key": .string(blob.key),
                                           "size": .int(Int64(blob.ciphertext.count - Blob.overhead)), "mime": "image/png"]), on: theirs)
        let copy = try #require(library.addNote("Copy"))
        let id = try #require(AttachmentLink.ids(in: store.adopt(AttachmentLink.markdown(theirs.id), into: copy)).first)
        try await Task.sleep(for: .milliseconds(60))
        #expect([.waiting, .uploading].contains(store.state(of: id)))
        // The other device sends it, and the server then has it for both.
        server.state.withLock { $0.blobs[theirs.id] = blob.ciphertext; $0.blobs[id] = blob.ciphertext }
        try await syncEventually("noticing") { store.state(of: id) == .stored }
        #expect(server.state.withLock { $0.uploads } == 0)
    }

    @Test func anOldServerIsAskedAgainLater() async throws {
        server.fail(SealedClient.Failure.server(status: 404, error: "not found"))
        let store = try AttachmentStore(library: library, folder: folder.appending(path: "later"), transport: server, configuration: {
            var c = AttachmentStore.Configuration(); c.firstRetry = .milliseconds(5); c.serverUpdateRetry = .milliseconds(80); return c
        }())
        let id = try await store.addImage(picture(30, 20, .png), to: note).attachment.id
        try await syncEventually("the refusal") { if case .failed = store.state(of: id) { true } else { false } }
        server.fail(nil)
        try await syncEventually("the upload") { store.state(of: id) == .stored }
    }

    @Test func oneTakenBackLeavesNothingAndIsNotSent() async throws {
        server.fail(URLError(.notConnectedToInternet))
        let store = try open(), id = try await store.addImage(picture(30, 20, .png), to: note).attachment.id
        library.takeBack(RecordRef(.attachment, id))
        #expect(try library.lastError == nil && library.store.records(.attachment, includeDeleted: false).isEmpty)
        server.fail(nil)
        store.kick()
        try await syncEventually("giving it up") { !store.isSending }
        #expect(server.state.withLock { $0.uploads } == 0)
    }

    @Test func aPictureOfANoteDeletedForGoodIsNotSent() async throws {
        server.fail(URLError(.notConnectedToInternet))
        let store = try open(), id = try await store.addImage(picture(30, 20, .png), to: note).attachment.id
        try library.store.perform(.delete, on: RecordRef(.note, note))
        try library.store.perform(.purge, on: RecordRef(.note, note))
        server.fail(nil)
        store.kick()
        try await syncEventually("giving it up") { !store.isSending }
        #expect(server.state.withLock { $0.uploads } == 0 && store.state(of: id) == .stored && store.attachment(id) == nil)
    }
}
