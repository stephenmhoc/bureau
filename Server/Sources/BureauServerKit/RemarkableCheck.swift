import BureauCore
import BureauEngine
import Foundation

/// What bringing a folder in would do, without doing it: nothing is kept, and the report has only counts and reasons.
public enum RemarkableCheck {
    public static func run(_ source: RemarkableSource, now: Date = Date()) throws -> String {
        let folder: RemarkableFolder, reading: RemarkableFolder.Reading
        do {
            folder = try RemarkableFolder(source)
            var memory = RemarkableFolder.Memory()
            reading = try folder.read(&memory, now: now)
        } catch RemarkableFolder.Trouble.missing { return "There's no such folder, or it can't be opened.\n"
        } catch RemarkableFolder.Trouble.busy { return "The other job is at work, or was cut off. The server would wait for it.\n"
        } catch RemarkableFolder.Trouble.unreadable { return "The folder's lists can't be read. The server would try again later.\n" }

        // Everything the server does, in a database of its own in memory.
        let store = try ServerStore(), (pages, late) = try RemarkableImporter.pages(reading, source, store, now: now)
        var done = ScanChanges(), failed = 0, withText = 0
        for c in pages {
            var page = c.page
            page.transcript = c.transcript.flatMap { folder.transcript($0, now: now) }
            guard let picture = folder.picture(c.picture, hash: page.hash) else { failed += 1; continue }
            do {
                // Only its id is needed, not the picture itself.
                let blob = try Blob.seal(Data(page.hash.utf8))
                try store.blobStored(blob.id, bytes: blob.ciphertext.count, now: now) { true }
                done += try store.bring(page, image: ScanImage(blob: blob, size: picture.data.count, width: picture.width, height: picture.height), now: now)
                if page.transcript != nil { withText += 1 }
            } catch { failed += 1 }
        }
        let torn = zip(reading.found, try store.settle(reading.found.map(\.book), isCutOff: reading.moment.isCutOff, now: now)).reduce(0) { n, it in n + zip(it.0.pages, it.1).count { !$0.isBlank && $1 == nil } }
        let again = try pages.count { c in
            var page = c.page
            page.transcript = c.transcript.flatMap { folder.transcript($0, now: now) }
            return try store.need(of: page, now: now) == .image
        }
        var left = reading.left
        if torn > 0 { left[.torn] = torn }
        if late > 0 { left[.late] = late }

        var lines = [("notebooks", reading.found.count), ("  with their own file in the folder", reading.found.count { $0.book.own != nil }),
                     ("  under a stand-in, their file being another's or unreadable", reading.found.count { $0.book.own == nil }),
                     ("pages that would come in", done.made), ("  with text", withText), ("  without text", done.made - withText),
                     ("to-dos suggested on the first day", done.todos), ("pages that failed", failed), ("pages a second look would bring in again", again)]
        lines += RemarkableFolder.Reason.allCases.compactMap { r in left[r].map { ("left or incomplete: " + r.rawValue, $0) } }
        return lines.map { "\($0.1)\t\($0.0)\n" }.joined()
    }
}
