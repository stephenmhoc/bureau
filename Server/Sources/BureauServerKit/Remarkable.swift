import BureauCore
import BureauEngine
import Foundation
import Logging

/// Brings the pages in a folder that another job fills from a reMarkable in as handwritten notes. It only ever reads there.
/// See "reMarkable" in ARCHITECTURE.md. The log has counts and nothing of what's written, or where.
public actor RemarkableImporter {
    /// Between looks.
    static let interval = Duration.seconds(300)

    let source: RemarkableSource
    let blobs: BlobService
    let store: ServerStore
    let notifier: SeqNotifier
    private var memory = RemarkableFolder.Memory()
    /// Notes sent back after a restore that have been looked at, as they were then.
    private var gathered: [UUID: Int64] = [:]
    private var isRunning = false
    /// Pages that couldn't be brought in, and until when not to try that version again: each try leaves a picture on the disk.
    private var failed: [String: (hash: String, until: Date)] = [:]
    /// What was last said to be in the way, so that it isn't said every few minutes.
    private var trouble = ""

    init(source: RemarkableSource, blobs: BlobService, store: ServerStore, notifier: SeqNotifier) {
        (self.source, self.blobs, self.store, self.notifier) = (source, blobs, store, notifier)
    }

    /// At once, and then every few minutes.
    public func watch(logger: Logger) async {
        repeat { await run(logger: logger) } while (try? await Task.sleep(for: Self.interval)) != nil
    }

    private enum Step { case nothing, unread, moved, record(ScanPage), image(ScanPage, ScanImage) }

    /// One look at the folder. What can't be read now is there the next time.
    @discardableResult
    public func run(logger: Logger, now: Date = Date()) async -> ScanChanges {
        var done = ScanChanges()
        guard !isRunning else { return done }
        isRunning = true
        defer { isRunning = false }
        let source = source, store = store
        var unread = 0, problem = "", isFull = false
        do {
            // Devices first: they have what the server lost, and what I did to it.
            guard try await blocking({ try !store.wasJustRestored(now: now) }) else { return done }
            let known = memory
            let (pages, moment, trouble, memory) = try await blocking {
                var memory = known
                let reading = try RemarkableFolder(source).read(&memory, now: now)
                return (try Self.pages(reading, source, store, now: now), reading.moment, reading.left.filter { $0.key.isTrouble }.values.reduce(0, +), memory)
            }
            self.memory = memory
            unread = trouble
            loop: for candidate in pages where !Task.isCancelled {
                let page = candidate.page, key = "\(page.document)/\(page.page)"
                if let f = failed[key], f.hash == page.hash, now < f.until { unread += 1; continue }
                // A page at a time in memory, and everyone else gets a turn at the database in between.
                do {
                    let step = try await blocking { [isFull] in try Self.look(at: candidate, in: source, moment, store, takesImages: !isFull, now: now) }
                    switch step {
                    case .nothing: continue
                    case .unread: unread += 1
                    case .moved: problem = "busy"; break loop
                    case .record(let page): done += try await blocking { try store.bring(page, now: now) }
                    case .image(let page, let image):
                        try await blobs.add(image.blob, now: now)
                        done += try await blocking { try store.bring(page, image: image, now: now) }
                    }
                } catch BlobError.full {
                    // Transcripts can still come.
                    (isFull, problem) = (true, "storage full")
                } catch let e where !(e is RemarkableFolder.Trouble) {
                    // One page that can't be brought in doesn't keep out the rest.
                    failed[key] = (page.hash, now + 86_400)
                    problem = "\(type(of: e))"
                    unread += 1
                }
            }
            // Any of them may be of a page that has only now come in.
            if done.made + done.images > 0 { gathered = [:] }
            if problem != "busy" { for stray in try await blocking({ try store.strayScans() }) where gathered[stray.note] != stray.seq {
                let files = blobs.files
                let isDone = try await blocking {
                    // Its picture may still be on its way.
                    guard let bytes = files.path(stray.blob).flatMap({ try? Data(contentsOf: $0) }), let picture = try? Blob.open(bytes, id: stray.blob, key: stray.key) else { return false }
                    try store.gather(stray.note, ink: PagePicture.ink(picture), now: now)
                    return true
                }
                if isDone { gathered[stray.note] = stray.seq }
            } }
            try await blocking { try store.dropOldScans(now: now) }
        } catch RemarkableFolder.Trouble.busy { problem = "busy"
        } catch RemarkableFolder.Trouble.missing { problem = "the folder isn't there"
        } catch RemarkableFolder.Trouble.unreadable { problem = "the folder can't be read"
        } catch { problem = "\(type(of: error))" }

        // Once, however many there were, so devices fetch them together.
        if let seq = try? await blocking({ try store.currentSeq() }) { await notifier.advance(to: seq) }
        if done != ScanChanges() {
            logger.info("handwritten pages brought in", metadata: ["new": "\(done.made)", "images": "\(done.images)", "transcripts": "\(done.texts)", "suggestions": "\(done.todos)"])
        }
        // The other job is at work for part of every hour. That's no trouble.
        guard problem != "busy" else { return done }
        let trouble = problem.isEmpty && unread == 0 ? "" : "\(problem) \(unread)"
        if trouble != self.trouble, !trouble.isEmpty { logger.warning("handwritten pages left for later", metadata: ["reason": "\(problem.isEmpty ? "unreadable" : problem)", "count": "\(unread)"]) }
        self.trouble = trouble
        return done
    }

    /// A page of the folder, with what it is.
    struct Candidate: Sendable { var page: ScanPage, picture: [String], transcript: [String]? }

    /// Works out which page each picture is. The newest come first: they're what I'm waiting for, and what the day's
    /// suggestions should be about.
    static func pages(_ reading: RemarkableFolder.Reading, _ source: RemarkableSource, _ store: ServerStore, now: Date) throws -> [Candidate] {
        zip(reading.found, try store.settle(reading.found.map(\.book), now: now)).flatMap { found, places in
            zip(found.pages, places).compactMap { page, place in
                guard let place, !page.isBlank else { return nil }
                return Candidate(page: ScanPage(document: place.document, page: place.page, hash: page.hash, from: "reMarkable", name: place.name, folder: place.folder, place: place.place,
                                                places: place.places, firstSeen: found.firstSeen, written: page.written, reader: source.reader),
                                 picture: page.picture, transcript: page.transcript)
            }
        }.sorted { a, b in (b.page.written ?? "", a.page.name, a.page.place) < (a.page.written ?? "", b.page.name, b.page.place) }
    }

    private static func look(at candidate: Candidate, in source: RemarkableSource, _ moment: RemarkableFolder.Moment, _ store: ServerStore, takesImages: Bool, now: Date) throws -> Step {
        let folder = try RemarkableFolder(source)
        var page = candidate.page
        page.transcript = candidate.transcript.flatMap { folder.transcript($0, now: now) }
        var image: ScanImage?
        switch try store.need(of: page, now: now) {
        case .nothing: return .nothing
        case .record: break
        case .image:
            guard takesImages else { return .nothing }
            guard let picture = folder.picture(candidate.picture, hash: page.hash) else { return .unread }
            image = ScanImage(blob: try Blob.seal(picture.data), size: picture.data.count, width: picture.width, height: picture.height)
        }
        // The transcript was read before the other job began again, or it could be another page's.
        guard (try? folder.moment()) == moment else { return .moved }
        return image.map { .image(page, $0) } ?? .record(page)
    }
}
