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
    private(set) var memory = RemarkableFolder.Memory()
    /// Notes sent back after a restore that have been looked at, as they were then.
    private var gathered: [UUID: Int64] = [:]
    private var isRunning = false
    /// Pages that couldn't be brought in, and when to try that version again: soon, and then less and less often.
    private var failed: [String: (hash: String, until: Date, wait: TimeInterval, why: String)] = [:]
    /// Since when the other job has been at work every time.
    private var busySince: Date?
    /// One that has been for so long was cut off, or never gets anywhere.
    static let stuck: TimeInterval = 2 * 3600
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
            // What was read is kept even if the other job began meanwhile, or a folder this size might never be read whole.
            let (memory, read) = try await blocking {
                var memory = known
                let read = Result {
                    let reading = try RemarkableFolder(source).read(&memory, now: now), (pages, late) = try Self.pages(reading, source, store, now: now)
                    return (pages, reading.moment, late + reading.left.filter { $0.key.isTrouble }.values.reduce(0, +))
                }
                return (memory, read)
            }
            self.memory = memory
            let (pages, moment, trouble) = try read.get()
            unread = trouble
            loop: for candidate in pages where !Task.isCancelled {
                let page = candidate.page, key = "\(page.document)/\(page.page)"
                if let f = failed[key], f.hash == page.hash, now < f.until { (unread, problem) = (unread + 1, f.why); continue }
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
                        do {
                            let made = try await blocking { try store.bring(page, image: image, now: now) }
                            done += made
                            if made.images == 0 { try await blobs.drop(image.blob.id) }
                        } catch {
                            try? await blobs.drop(image.blob.id)
                            throw error
                        }
                    }
                    failed[key] = nil
                } catch BlobError.full {
                    // Transcripts can still come.
                    (isFull, problem) = (true, "storage full")
                } catch let e where !(e is RemarkableFolder.Trouble) {
                    // One page that can't be brought in doesn't keep out the rest.
                    let wait = failed[key].flatMap { $0.hash == page.hash ? min($0.wait * 2, 86_400) : nil } ?? 240
                    problem = "\(type(of: e))"
                    failed[key] = (page.hash, now + wait, wait, problem)
                    unread += 1
                }
            }
            // Any of them may be of a page that has only now come in.
            if done.made + done.images > 0 { gathered = [:] }
            if problem != "busy" { for stray in try await blocking({ try store.strayScans() }) where gathered[stray.note] != stray.seq {
                try await blocking { try store.gather(stray.note, now: now) }
                gathered[stray.note] = stray.seq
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
        if problem == "busy" {
            busySince = busySince ?? now
            guard now.timeIntervalSince(busySince!) > Self.stuck else { return done }
            problem = "the other job has been at work for hours"
        } else { busySince = nil }
        let trouble = problem.isEmpty && unread == 0 ? "" : "\(problem) \(unread)"
        if trouble != self.trouble, !trouble.isEmpty { logger.warning("handwritten pages left for later", metadata: ["reason": "\(problem.isEmpty ? "unreadable" : problem)", "count": "\(unread)"]) }
        self.trouble = trouble
        return done
    }

    /// A page of the folder, with what it is.
    struct Candidate: Sendable { var page: ScanPage, picture: [String], transcript: [String]? }

    /// Works out which page each picture is. The newest come first: they're what I'm waiting for, and what the day's
    /// suggestions should be about.
    /// `late` is how many must wait for the other job's next run.
    static func pages(_ reading: RemarkableFolder.Reading, _ source: RemarkableSource, _ store: ServerStore, now: Date) throws -> (pages: [Candidate], late: Int) {
        let places = try store.settle(reading.found.map(\.book), isCutOff: reading.moment.isCutOff, now: now)
        let pages: [Candidate] = zip(reading.found, places).flatMap { found, places -> [Candidate] in
            zip(found.pages, places).compactMap { page, place -> Candidate? in
                guard let place, !page.isBlank else { return nil }
                return Candidate(page: ScanPage(document: place.document, page: place.page, hash: page.hash, from: "reMarkable", name: place.name, folder: place.folder, place: place.place,
                                                places: place.places, firstSeen: found.firstSeen, written: page.written, reader: source.reader),
                                 picture: page.picture, transcript: page.transcript)
            }
        }.sorted { a, b in (b.page.written ?? "", a.page.name, a.page.place) < (a.page.written ?? "", b.page.name, b.page.place) }
        let late = zip(reading.found, places).filter(\.1.isEmpty).map(\.0.pages.count).reduce(0, +)
        return (pages, late)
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
            guard let picture = folder.picture(candidate.picture, hash: page.hash) else { return (try? folder.moment()) == moment ? .unread : .moved }
            image = ScanImage(blob: try Blob.seal(picture.data), size: picture.data.count, width: picture.width, height: picture.height)
        }
        // The transcript was read before the other job began again, or it could be another page's.
        guard (try? folder.moment()) == moment else { return .moved }
        return image.map { .image(page, $0) } ?? .record(page)
    }
}
