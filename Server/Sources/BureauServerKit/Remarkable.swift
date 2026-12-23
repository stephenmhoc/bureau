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
    private var notebooks: RemarkableFolder.Notebooks = [:]
    private var isRunning = false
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
        var unread = 0, problem = ""
        do {
            let known = notebooks
            let (reading, notebooks) = try await blocking {
                var known = known
                return (try RemarkableFolder(source).read(known: &known, now: now), known)
            }
            self.notebooks = notebooks
            unread = reading.unread
            // The newest first: they're what I'm waiting for, and what the day's suggestions should be about.
            let pages = reading.pages.sorted { a, b in
                (b.page.written ?? "", a.page.name, a.page.place) < (a.page.written ?? "", b.page.name, b.page.place)
            }
            loop: for candidate in pages where !Task.isCancelled {
                // A page at a time in memory, and everyone else gets a turn at the database in between.
                let step = try await blocking { try Self.look(at: candidate, in: source, reading.moment, store, now: now) }
                switch step {
                case .nothing: continue
                case .unread: unread += 1
                case .moved: problem = "busy"; break loop
                case .record(let page): done += try await blocking { try store.bring(page, now: now) }
                case .image(let page, let image):
                    try await blobs.add(image.blob, now: now)
                    done += try await blocking { try store.bring(page, image: image, now: now) }
                }
            }
            try await blocking { try store.dropOldScans(now: now) }
        } catch RemarkableFolder.Trouble.busy { problem = "busy"
        } catch RemarkableFolder.Trouble.missing { problem = "the folder isn't there"
        } catch RemarkableFolder.Trouble.unreadable { problem = "the folder can't be read"
        } catch BlobError.full { problem = "storage full"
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

    private static func look(at candidate: RemarkableFolder.Candidate, in source: RemarkableSource, _ moment: RemarkableFolder.Moment, _ store: ServerStore, now: Date) throws -> Step {
        let folder = try RemarkableFolder(source)
        var page = candidate.page
        page.transcript = candidate.transcript.flatMap { folder.transcript($0, now: now) }
        var image: ScanImage?
        switch try store.need(of: page, now: now) {
        case .nothing: return .nothing
        case .record: break
        case .image:
            guard let picture = folder.picture(candidate.picture) else { return .unread }
            image = ScanImage(blob: try Blob.seal(picture.data), size: picture.data.count, width: picture.width, height: picture.height)
        }
        // Read while the other job hadn't begun again, or it could be another page's.
        guard (try? folder.moment()) == moment else { return .moved }
        return image.map { .image(page, $0) } ?? .record(page)
    }
}
