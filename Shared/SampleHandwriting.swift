#if DEBUG
import BureauCore
import BureauKit
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Made-up pages from a made-up tablet, for `-BureauSampleData`: one read and with to-dos, one nobody has read yet, and one of a
/// notebook of its own. They come as a pull from the server would bring them, and their images are drawn here.
/// `-BureauSamplePagesAway YES` leaves the images out, as on a device that's offline.
@MainActor
enum SampleHandwriting {
    struct Page {
        var document: String, folder: [String], page: Int, pages: Int
        var title: String, body = "", reader: String? = nil
        /// How many days ago it was written.
        var ago: Int
        var draw: (inout Pen) -> Void
    }

    static let pages: [Page] = [
        Page(document: "Offsite", folder: ["Work"], page: 2, pages: 3, title: "Offsite — sync and agents",
             body: "## Sync has to work on the work laptop\n\n- Personal sync server OK if IT signs off\n- Agents get the same API everywhere\n\nLaptop → server → phone\n",
             reader: "Nightly", ago: 1) { pen in
            pen.write("Sync has to work on the work laptop", at: 150, 190, size: 34)
            pen.write("- Personal sync server OK if IT signs off", at: 150, 330)
            pen.write("- Agents get the same API everywhere", at: 150, 440)
            for (i, word) in ["Laptop", "server", "phone"].enumerated() {
                let x = 150 + CGFloat(i) * 390
                pen.box(CGRect(x: x, y: 640, width: 300, height: 180))
                pen.write(word, at: x + 70, 745)
                if i < 2 { pen.line([CGPoint(x: x + 306, y: 732), CGPoint(x: x + 384, y: 729)]) }
            }
            for (i, item) in ["Ask IT about personal sync servers", "Write the API spec for agents"].enumerated() {
                let y = 1080 + CGFloat(i) * 130
                pen.box(CGRect(x: 150, y: y - 38, width: 46, height: 46))
                pen.write(item, at: 230, y)
            }
        },
        Page(document: "Offsite", folder: ["Work"], page: 3, pages: 3, title: "Offsite, page 3", ago: 1) { pen in
            pen.write("Who does what", at: 150, 200, size: 34)
            for (i, item) in ["Venue and lunch", "Agenda by Thursday", "Print the roadmap", "Rooms for the second day"].enumerated() { pen.write("- " + item, at: 150, 350 + CGFloat(i) * 115) }
            pen.line([CGPoint(x: 150, y: 1000), CGPoint(x: 420, y: 880), CGPoint(x: 700, y: 940), CGPoint(x: 1180, y: 850)])
            pen.line([CGPoint(x: 150, y: 860), CGPoint(x: 150, y: 1180), CGPoint(x: 1230, y: 1180)])
        },
        Page(document: "Garden plan", folder: [], page: 1, pages: 1, title: "Garden plan",
             body: "Raised beds along the south wall\n\n- Tomatoes and basil\n- Beans on the fence\n- Leave room for the bench\n\nOrder seeds before March\n", reader: "Nightly", ago: 24) { pen in
            pen.write("Raised beds along the south wall", at: 150, 190, size: 34)
            for (i, item) in ["Tomatoes and basil", "Beans on the fence", "Leave room for the bench"].enumerated() { pen.write("- " + item, at: 150, 330 + CGFloat(i) * 110) }
            pen.box(CGRect(x: 160, y: 760, width: 1040, height: 620))
            for i in 0..<3 { pen.box(CGRect(x: 230 + CGFloat(i) * 320, y: 830, width: 250, height: 150)) }
            pen.write("bench", at: 600, 1270)
            pen.write("Order seeds before March", at: 150, 1580)
        },
    ]

    /// Adds the pages to a library, and their images to `files`. Once: a second time does nothing.
    static func fill(_ library: Library, _ files: AttachmentStore?) {
        guard let files, !library.snapshot.hasNotes(in: .handwritten) else { return }
        let isAway = UserDefaults.standard.bool(forKey: "BureauSamplePagesAway")
        let same = library.addTodo("Ask Priya if IT allows a personal sync server", at: .anytime)
        for (i, page) in pages.enumerated() {
            // A little apart, and before anything written today.
            let note = UUID.v7(now: .now.addingTimeInterval(-Double(page.ago) * 86_400 - Double(i) * 60))
            bring(page, as: note, to: library, files, isAway: isAway)
            guard i == 0, let same else { continue }
            let todo = RecordRef(.todo, .v7()), to = Value.string(RecordRef(.note, note).description)
            pull([(todo, ["title": "Write the API spec for agents", "state": "suggested", "sortKey": "U", "source": .string("scan:\(note.uuidString.lowercased())#1")]),
                  (RecordRef(.link, .v7()), ["from": .string(todo.description), "to": to]),
                  (RecordRef(.link, .v7()), ["from": .string(RecordRef(.todo, same).description), "to": to, "kind": .string(Link.same)])], into: library)
        }
    }

    /// A page as it comes in, or comes again once it has been written on or read.
    static func bring(_ page: Page, as note: UUID, to library: Library, _ files: AttachmentStore, isAway: Bool = false) {
        guard let png = image(of: page), let kept = try? files.keepSample(png, isAway: isAway) else { return }
        let image = RecordRef(.attachment, .v7()), ref = RecordRef(.note, note)
        var scan = Scan(from: "reMarkable", document: page.document, page: page.page, pages: page.pages,
                        written: library.today.adding(days: -page.ago, calendar: library.calendar).description, image: image.id)
        (scan.folder, scan.reader) = (page.folder, page.reader)
        pull([(image, ["owner": .string(ref.description), "blob": .string(kept.blob), "key": .string(kept.key), "mime": "image/png", "size": .int(Int64(png.count)),
                       "width": .int(Int64(size.width)), "height": .int(Int64(size.height))]),
              (ref, ["kind": .string(NoteKind.handwritten.rawValue), "title": .string(page.title), Schema.body: .string(page.body), Schema.scan: scan.value,
                     "source": .string("sample:\(page.document)#\(page.page)")])], into: library)
    }

    private static func pull(_ records: [(ref: RecordRef, fields: Fields)], into library: Library) {
        let server = Actor.system(job: "remarkable"), at = (try? library.store.cursor()) ?? 0
        let states = records.enumerated().map { i, r in
            RecordState(ref: r.ref, fields: r.fields, clocks: [:], deleted: false, createdBy: server, updatedBy: server, seq: at + Int64(i) + 1)
        }
        try? library.store.apply(PullResponse(records: states, cursor: at + Int64(states.count), more: false))
        library.reload()
    }

    // MARK: Drawing

    /// As the tablet's own pages are.
    static let size = CGSize(width: 1404, height: 1872)

    /// Drawn once: it's slow, and the same each time.
    static func image(of page: Page) -> Data? {
        let key = "\(page.document)#\(page.page)"
        if let done = drawn[key] { return done }
        let png = draw(page)
        drawn[key] = png
        return png
    }

    private static var drawn: [String: Data] = [:]

    private static func draw(_ page: Page) -> Data? {
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        var pen = Pen(context: context)
        page.draw(&pen)
        let out = NSMutableData()
        guard let image = context.makeImage(), let to = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(to, image, nil)
        return CGImageDestinationFinalize(to) ? out as Data : nil
    }

    /// An unsteady hand, the same each time. Places are from the top left.
    struct Pen {
        let context: CGContext
        private var seed: UInt64 = 7

        init(context: CGContext) {
            self.context = context
            context.setStrokeColor(CGColor(red: 0.1, green: 0.1, blue: 0.1, alpha: 1))
            context.setLineWidth(4.5)
            context.setLineCap(.round)
            context.setLineJoin(.round)
        }

        /// Up to `most` either way.
        private mutating func shake(_ most: CGFloat) -> CGFloat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return (CGFloat(seed >> 40) / CGFloat(1 << 24) * 2 - 1) * most
        }

        mutating func line(_ points: [CGPoint]) {
            guard let first = points.first else { return }
            context.move(to: CGPoint(x: first.x, y: SampleHandwriting.size.height - first.y))
            for (a, b) in zip(points, points.dropFirst()) {
                let mid = CGPoint(x: (a.x + b.x) / 2 + shake(5), y: (a.y + b.y) / 2 + shake(5))
                context.addQuadCurve(to: CGPoint(x: b.x, y: SampleHandwriting.size.height - b.y), control: CGPoint(x: mid.x, y: SampleHandwriting.size.height - mid.y))
            }
            context.strokePath()
        }

        mutating func box(_ r: CGRect) {
            let give = min(r.width, r.height) * 0.04
            var corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            corners = corners.map { CGPoint(x: $0.x + shake(give), y: $0.y + shake(give)) }
            line(corners + [corners[0]])
        }

        mutating func write(_ words: String, at x: CGFloat, _ y: CGFloat, size: CGFloat = 30) {
            var x = x
            let font = CTFontCreateWithName("BradleyHandITCTT-Bold" as CFString, size * 1.9, nil)
            for word in words.split(separator: " ") {
                let text = NSAttributedString(string: String(word), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
                let line = CTLineCreateWithAttributedString(text)
                context.saveGState()
                context.translateBy(x: x, y: SampleHandwriting.size.height - y + shake(5))
                context.rotate(by: shake(0.025))
                context.textPosition = .zero
                CTLineDraw(line, context)
                context.restoreGState()
                x += CTLineGetTypographicBounds(line, nil, nil, nil) + size * 0.55 + shake(4)
            }
        }
    }
}
#endif
