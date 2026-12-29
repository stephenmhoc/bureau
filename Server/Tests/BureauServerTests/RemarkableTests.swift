import BureauCore
@testable import BureauEngine
@testable import BureauServerKit
import Crypto
import Foundation
import Logging
import Testing

/// A made-up tablet, and the job that copies it into a folder, step for step as that does it, bad habits included.
final class Tablet {
    struct Page {
        var id = UUID()
        /// Each word is a stroke. nil: never written on, and "" has been.
        var ink: String?
    }
    struct Notebook {
        var id = UUID()
        /// Where the job says it is.
        var path: String
        var pages: [Page]
        /// Its real name, where a slash in it made a folder of the path.
        var name: String?
        var torn: Set<UUID> = []
        /// An older notebook lists its pages differently, and then they're drawn in that order.
        var isOld = false
        var isPacked = false, failsToDraw = false
        var written: [Page] { pages.filter { $0.ink != nil } }
        var sorted: [Page] { written.sorted { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() } }
        var drawn: [Page] { isOld ? written : sorted }
    }

    let root = FileManager.default.temporaryDirectory.appending(path: "bureau-tablet-\(UUID().uuidString)")
    var notebooks: [Notebook] = []
    var today = "2026-12-07"
    private var entries: [String: [String: Any]] = [:], raw: [String: Notebook] = [:], transcripts: [String: [String: Any]] = [:]
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ data: Data, age: TimeInterval = 600) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date() - age], ofItemAtPath: url.path)
    }
    func write(json: Any, _ path: String) throws { try write(path, JSONSerialization.data(withJSONObject: json)) }
    func status(_ s: String, at: String = "1") throws { try write(json: ["status": s, "at": at], "last-run.json") }
    static func sha(_ data: Data) -> String { Blob.hex(SHA256.hash(data: data)) }

    private var runs = 0
    /// - Parameter diesAfter: how many changed notebooks it gets done before it fails.
    func sync(diesAfter: Int = .max) throws {
        var left = diesAfter
        runs += 1
        try status("running", at: "\(runs)")
        func base(_ n: Notebook) -> String { String(n.path.split(separator: "/").last!) }
        let names = Dictionary(grouping: notebooks, by: base)
        var now: [String: [String: Any]] = [:], strokes: [String: [Int]] = [:], order: [String] = []
        for n in notebooks.sorted(by: { $0.path < $1.path }) {
            let job = names[base(n)]!.count == 1 ? base(n) : n.path.replacingOccurrences(of: "/", with: "__"), old = entries[job], digest = Self.digest(n)
            order.append(job)
            if let old, old["sha256"] as? String == digest { now[job] = old; continue }
            if left == 0 { return try status("error", at: "\(runs) failed") }
            left -= 1
            raw[base(n)] = n
            try write("raw/\(base(n)).rmdoc", Self.zip(n))
            var d: [String: Any] = ["id": job, "file": base(n) + ".rmdoc", "sha256": digest, "path": n.path, "updated_at": today + "T09:00:00+00:00", "first_seen": old?["first_seen"] ?? today + "T09:00:00+00:00"]
            if n.failsToDraw { d["render_error"] = "no" } else {
                let folder = root.appending(path: "pages/\(job)")
                try? FileManager.default.removeItem(at: folder)
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for (i, p) in n.drawn.enumerated() { try write("pages/\(job)/" + Self.file(i + 1) + ".png", Self.png(p.ink ?? "")) }
                strokes[job] = n.drawn.map { $0.ink!.split(separator: " ").count }
                (d["pages"], d["strokes"]) = (n.drawn.count, strokes[job]!.reduce(0, +))
            }
            now[job] = d
        }
        if diesAfter < .max { return try status("error", at: "\(runs) failed") }
        for job in order {
            var d = now[job]!
            let was = Dictionary(uniqueKeysWithValues: (entries[job]?["page_records"] as? [[String: Any]] ?? []).map { ($0["page"] as! Int, $0) })
            // From the file that's there, whoever's it is.
            var records = raw[String((d["file"] as! String).dropLast(6))]!.sorted.enumerated().map { i, p -> [String: Any] in
                var r: [String: Any] = ["page": i + 1, "sha256": Self.sha(Self.strokes(p))]
                let old = was[i + 1], isSame = old?["sha256"] as? String == r["sha256"] as? String
                r["content_date"] = isSame ? old!["content_date"] : today
                if isSame, let s = old!["strokes"] { r["strokes"] = s }
                return r
            }
            if let s = strokes[job] { for i in records.indices where i < s.count { records[i]["strokes"] = s[i] } }
            d["page_records"] = records
            now[job] = d
        }
        entries = now
        try write(json: ["documents": order.map { now[$0]! }, "synced_at": today], "manifest.json")
        try status("ok", at: "\(runs) done")
    }

    /// Reads what the job thinks hasn't been.
    func transcribe(age: TimeInterval = 300, _ text: (Page) -> String = { "Says \($0.ink!)\n" }) throws {
        for (job, d) in entries {
            let n = notebooks.first { $0.path == d["path"] as? String }!, isGuide = ["Go further", "Learn the basics"].contains(job), isEmpty = (d["strokes"] as? Int ?? 0) == 0
            for r in d["page_records"] as! [[String: Any]] {
                let i = r["page"] as! Int, key = "\(job)#\(i)", sha = r["sha256"] as! String
                var t: [String: Any] = ["doc": job, "page": i, "page_sha": sha, "content_date": r["content_date"]!]
                if isGuide || isEmpty { t["status"] = isGuide ? "skipped-stock" : "skipped-empty"; transcripts[key] = t; continue }
                if transcripts[key]?["transcribed_sha"] as? String == sha { continue }
                guard i <= n.drawn.count else { continue }
                let file = "pages/\(job)/" + Self.file(i) + ".md"
                try write(file, Data(text(n.drawn[i - 1]).utf8), age: age)
                (t["status"], t["transcribed_sha"], t["file"]) = ("transcribed", sha, file)
                transcripts[key] = t
            }
        }
        try write(json: transcripts, "transcripts.json")
    }

    func save() throws { try sync(); try transcribe() }
    /// As if the job had never run before.
    func forget() { (entries, raw, transcripts) = ([:], [:], [:]); try? FileManager.default.removeItem(at: root) }

    static func file(_ n: Int) -> String { "page-\(n < 10 ? "0" : "")\(n)" }
    static func strokes(_ p: Page) -> Data { Data("strokes of \(p.id): \(p.ink!)".utf8) }

    static func members(_ n: Notebook) -> [(String, Data)] {
        let id = n.id.uuidString.lowercased()
        func json(_ v: Any) -> Data { try! JSONSerialization.data(withJSONObject: v, options: .sortedKeys) }
        let content: Any = n.isOld ? ["pages": n.pages.map { $0.id.uuidString.lowercased() }] : ["cPages": ["pages": n.pages.map { p -> [String: Any] in
            n.torn.contains(p.id) ? ["id": p.id.uuidString.lowercased(), "deleted": ["timestamp": "1:2", "value": 1]] : ["id": p.id.uuidString.lowercased()]
        }]]
        return [("\(id).content", json(content)), ("\(id).metadata", json(["visibleName": n.name ?? String(n.path.split(separator: "/").last!), "type": "DocumentType"]))]
            + n.written.map { ("\(id)/\($0.id.uuidString.lowercased()).rm", strokes($0)) }
    }

    static func digest(_ n: Notebook) -> String {
        var all = Data()
        for (name, data) in members(n).sorted(by: { $0.0 < $1.0 }) { all += Data(name.utf8) + Data(SHA256.hash(data: data)) }
        return sha(all)
    }

    static let side = 160

    /// Twelve squares for each word.
    static func png(_ ink: String, width: Int = side, end: Bool = true) -> Data {
        var marks: Set<Int> = []
        for word in ink.split(separator: " ") {
            let h = Array(SHA256.hash(data: Data(word.utf8)))
            for i in 0..<12 { marks.insert(Int(h[i]) % 100) }
        }
        var rows: [UInt8] = []
        rows.reserveCapacity((side * 3 + 1) * side)
        for y in 0..<side {
            rows.append(0)
            for x in 0..<side { for _ in 0..<3 { rows.append(marks.contains(y / 16 * 10 + x / 16) ? 0 : 255) } }
        }
        var out = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        // Without the checksums, which nothing here looks at.
        func chunk(_ kind: String, _ data: Data) { out += Data(big(data.count)) + Data(kind.utf8) + data + Data(big(0)) }
        chunk("IHDR", Data(big(width)) + Data(big(side)) + Data([8, 2, 0, 0, 0]))
        var packed = Data([0x78, 0x01])
        for start in stride(from: 0, to: rows.count, by: 65_535) {
            let piece = rows[start..<min(start + 65_535, rows.count)], n = piece.count
            packed += Data([start + n == rows.count ? 1 : 0, UInt8(n & 255), UInt8(n >> 8), UInt8(~n & 255), UInt8(~n >> 8 & 255)])
            packed += Data(piece)
        }
        chunk("IDAT", packed)
        return out + Data([0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82])
    }

    static func big(_ n: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) } }

    static func zip(_ n: Notebook) -> Data {
        func little(_ v: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        var out = Data(), list = Data(), count = 0
        for (name, data) in members(n) {
            // Deflated in one stored block, which is as good as any.
            let packed = n.isPacked ? Data([1] + little(data.count, 2) + little(~data.count & 0xFFFF, 2)) + data : data
            var common = Data()
            for (value, size) in [(20, 2), (0, 2), (n.isPacked ? 8 : 0, 2), (0, 4), (0, 4), (packed.count, 4), (data.count, 4), (name.utf8.count, 2), (0, 2)] { common += Data(little(value, size)) }
            list += Data(little(0x0201_4B50, 4)) + Data(little(20, 2)) + common
            for (value, size) in [(0, 2), (0, 2), (0, 2), (0, 4), (out.count, 4)] { list += Data(little(value, size)) }
            list += Data(name.utf8)
            out += Data(little(0x0403_4B50, 4)) + common
            out += Data(name.utf8) + packed
            count += 1
        }
        let sizes = (list: list.count, start: out.count)
        out += list
        for (value, size) in [(0x0605_4B50, 4), (0, 4), (count, 2), (count, 2), (sizes.list, 4), (sizes.start, 4), (0, 2)] { out += Data(little(value, size)) }
        return out
    }
}

@Suite struct Remarkable {
    let tablet = Tablet(), folder = FileManager.default.temporaryDirectory.appending(path: "bureau-rm-\(UUID().uuidString)"), logger = Logger(label: "test")

    func parts(skip: [String] = [], maxBytes: Int = 100 << 20) throws -> ServerParts {
        let keys = try KeyRing(current: (id: 7, privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation))
        let devices = try DeviceRegistry(Harness.tokens.map { .init(name: $0.key, tokenSHA256: DeviceRegistry.hash(token: $0.value)) })
        return try ServerParts(config: ServerConfig(keys: keys, devices: devices, databasePath: folder.path + ".sqlite", host: "127.0.0.1", port: 0, blobsDirectory: folder.path, maxBlobBytes: maxBytes,
                                                    remarkable: RemarkableSource(directory: tablet.root.path, reader: "scribe", skip: skip)))
    }

    func notes(_ parts: ServerParts) throws -> [String: String] {
        try parts.store.allRecords().filter { $0.ref.type == .note && !$0.deleted }.reduce(into: [:]) { $0[$1.fields["title"]?.string ?? ""] = $1.fields["body"]?.string }
    }

    /// Ids that sort the other way round from the notebook.
    static func pages(_ inks: [String?]) -> [Tablet.Page] {
        inks.enumerated().map { i, ink in Tablet.Page(id: UUID(uuidString: "\(9 - i)0000000-0000-4000-8000-\(UUID().uuidString.suffix(12))")!, ink: ink) }
    }

    func scan(_ parts: ServerParts, _ title: String) throws -> Scan? { try parts.store.allRecords().first { $0.fields["title"]?.string == title }.flatMap { Scan($0.fields["scan"]) } }

    /// The page's picture as a device would get it.
    func picture(_ parts: ServerParts, _ scan: Scan) throws -> Data {
        let image = try #require(try parts.store.record(RecordRef(.attachment, scan.image))), id = try #require(image.fields["blob"]?.string)
        return try Blob.open(Data(contentsOf: #require(BlobFiles(directory: folder.path).path(id))), id: id, key: #require(image.fields["key"]?.string))
    }

    @Test func pagesArriveAsNotes() async throws {
        let parts = try parts(skip: ["Work/Secret", " Lists/"]), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        let pages = Self.pages(["one", nil, "three", "four"])
        tablet.notebooks = [
            .init(path: "Journal/Letters", pages: pages, torn: [pages[3].id]), .init(path: "Single", pages: Self.pages(["alone"])),
            .init(path: "trash/Old", pages: Self.pages(["old"])), .init(path: "Go further", pages: Self.pages(["guide"])),
            .init(path: "Blank", pages: Self.pages([""])), .init(path: "Half", pages: Self.pages(["", "full"])),
            .init(path: "Work/Secret/Plans", pages: Self.pages(["secret"])), .init(path: "Work/Secretary", pages: Self.pages(["seen"])), .init(path: "Lists/Shopping", pages: Self.pages(["milk"])),
            .init(path: "Packed", pages: Self.pages(["p1", "p2"]), isPacked: true), .init(path: "Undrawn", pages: Self.pages(["x"]), failsToDraw: true),
            .init(path: "Older", pages: Self.pages(["o1", "o2"]), isOld: true), .init(path: "Home/10/26", pages: Self.pages(["day"]), name: "10/26"),
        ]
        try tablet.sync()
        // One that hasn't been labelled yet, too.
        let first = await importer.run(logger: logger)
        #expect(first.made == 10 && first.texts == 0)
        try tablet.transcribe()
        let done = await importer.run(logger: logger)
        // Each by its place in the notebook, whatever its number, and an old notebook's numbers go the other way.
        let expected = ["Letters, page 1": "Says one\n", "Letters, page 3": "Says three\n", "Single": "Says alone\n", "Half, page 2": "Says full\n", "Secretary": "Says seen\n",
                        "Packed, page 1": "Says p1\n", "Packed, page 2": "Says p2\n", "Older, page 1": "Says o1\n", "Older, page 2": "Says o2\n", "10/26": "Says day\n"]
        #expect(try notes(parts) == expected && done.made == 0 && done.texts == 10)
        let letters = try #require(try scan(parts, "Letters, page 3"))
        #expect(letters.from == "reMarkable" && letters.document == "Letters" && letters.folder == ["Journal"] && letters.pages == 3 && letters.reader == "scribe" && letters.written == "2026-12-07")
        #expect(try scan(parts, "10/26")?.folder == ["Home"])
        #expect(await parts.notifier.seq == (try parts.store.currentSeq()))
        for (title, ink) in [("Letters, page 3", "three"), ("Older, page 1", "o1"), ("Packed, page 2", "p2")] { #expect(try picture(parts, #require(try scan(parts, title))) == Tablet.png(ink)) }

        // Again, on this server and on another started on the same data.
        let seq = try parts.store.currentSeq(), other = try self.parts(skip: ["Work/Secret", "Lists"])
        #expect(await importer.run(logger: logger) == ScanChanges())
        #expect(await other.remarkable?.run(logger: logger) == ScanChanges())
        #expect(try parts.store.currentSeq() == seq)

        // A page added in front moves every number, takes the others' text out of the folder, and changes no note but in name.
        tablet.notebooks[0].pages.insert(.init(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, ink: "zero"), at: 0)
        tablet.today = "2026-12-09"
        try tablet.sync()
        #expect(await importer.run(logger: logger).made == 1)
        #expect(try notes(parts).filter { $0.key.hasPrefix("Letters") } == ["Letters, page 1": "", "Letters, page 2": "Says one\n", "Letters, page 4": "Says three\n"])
        #expect(try scan(parts, "Letters, page 4")?.reader == "scribe" && scan(parts, "Letters, page 4")?.written == "2026-12-07" && scan(parts, "Letters, page 1")?.written == "2026-12-09")

        // Gone from the tablet, they stay.
        tablet.notebooks = []
        try tablet.save()
        #expect(await importer.run(logger: logger) == ScanChanges())
        #expect(try notes(parts).count == 11)
    }

    @Test func namesakesEachKeepTheirOwn() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        // Two called 10/26, so both files are called 26, and one of them has more pages.
        tablet.notebooks = [.init(path: "Home/10/26", pages: Self.pages(["bean pole"]), name: "10/26"), .init(path: "Work/10/26", pages: Self.pages(["desk", "lamp"]), name: "10/26")]
        try tablet.save()
        await importer.run(logger: logger)
        let first = try notes(parts)
        #expect(first == ["26": "Says bean pole\n", "10/26, page 1": "Says desk\n", "10/26, page 2": "Says lamp\n"])
        for (title, ink) in [("26", "bean pole"), ("10/26, page 1", "desk"), ("10/26, page 2", "lamp")] { #expect(try picture(parts, #require(try scan(parts, title))) == Tablet.png(ink)) }
        #expect(try scan(parts, "26")?.folder == ["Home", "10"])
        let ref = try #require(try parts.store.allRecords().first { $0.fields["title"] == "26" }).ref

        // The other changes: that's no change of mine.
        let seq = try parts.store.record(ref)?.seq
        tablet.today = "2026-12-08"
        tablet.notebooks[1].pages[0].ink = "desk chair"
        try tablet.save()
        #expect(await importer.run(logger: logger).images == 1)
        #expect(try parts.store.record(ref)?.seq == seq)

        // I write in it, and its file is there: the same note, by its true name.
        tablet.notebooks[0].pages[0].ink = "bean pole net"
        try tablet.save()
        #expect(await importer.run(logger: logger).made == 0)
        let note = try #require(try parts.store.record(ref)), scan = try #require(Scan(note.fields["scan"]))
        #expect(note.fields["title"] == "10/26" && note.fields["body"] == "Says bean pole net\n" && scan.folder == ["Home"] && scan.document == "10/26")
        #expect(try notes(parts).count == 3 && picture(parts, scan) == Tablet.png("bean pole net"))

        // And when both change at once, neither is taken for the other.
        tablet.notebooks[0].pages[0].ink = "bean pole net seeds"
        tablet.notebooks[1].pages[1].ink = "lamp bulb"
        try tablet.save()
        await importer.run(logger: logger)
        #expect(try notes(parts) == ["10/26": "Says bean pole net seeds\n", "10/26, page 1": "Says desk chair\n", "10/26, page 2": "Says lamp bulb\n"])
    }

    @Test func aTranscriptIsTakenOnlyForThePageAsItIs() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        try tablet.sync()
        #expect(await importer.run(logger: logger).made == 1, "there's no list of transcripts yet")
        #expect(try notes(parts) == ["Plans": ""])
        // Being written right now, also by a clock that's ahead.
        for age in [5.0, -5] {
            try tablet.transcribe()
            try tablet.write("pages/Plans/page-01.md", Data("Says".utf8), age: age)
            #expect(await importer.run(logger: logger).texts == 0)
        }
        // Older than the picture.
        try tablet.write("pages/Plans/page-01.md", Data("Says".utf8), age: 900)
        #expect(await importer.run(logger: logger).texts == 0)
        for bad in [Data([0xFF, 0xFE, 0x00]), Data(), Data(" \n".utf8)] {
            try tablet.write("pages/Plans/page-01.md", bad, age: 300)
            #expect(await importer.run(logger: logger).texts == 0, "nothing to read")
        }
        try tablet.write("pages/Plans/page-01.md", Data("Says a\n".utf8), age: 300)
        #expect(await importer.run(logger: logger).texts == 1)
        // Gone from the folder, it isn't gone from the note.
        try FileManager.default.removeItem(at: tablet.root.appending(path: "pages/Plans/page-01.md"))
        #expect(await importer.run(logger: logger) == ScanChanges())
        #expect(try notes(parts) == ["Plans": "Says a\n"] && scan(parts, "Plans")?.reader == "scribe")
        // Saved for the page as it was, just as the job replaced its picture.
        tablet.notebooks[0].pages[0].ink = "a b"
        try tablet.sync()
        try tablet.write("pages/Plans/page-01.md", Data("Says a, late\n".utf8), age: 300)
        let done = await importer.run(logger: logger)
        #expect(try done.images == 1 && done.texts == 0 && notes(parts) == ["Plans": "Says a\n"])
    }

    @Test func whatIsHalfWrittenOrHostileWaits() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await importer.run(logger: logger) == ScanChanges(), "no folder")
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        func again() throws { tablet.forget(); try tablet.save() }
        func nothing(_ why: Comment) async throws {
            await importer.run(logger: logger)
            #expect(try notes(parts).isEmpty, why)
            try again()
        }
        try again()
        for status in ["running", "", "else"] { try tablet.status(status); try await nothing("not settled") }
        for file in ["last-run.json", "manifest.json", "transcripts.json"] {
            for bad in ["{\"documents\": [", "", "[1]", String(repeating: "[", count: 100_000)] { try tablet.write(file, Data(bad.utf8)); try await nothing("bad \(file)") }
            try tablet.write(file, Data(count: RemarkableFolder.maxJSON + 1)); try await nothing("too large")
        }
        let png = Tablet.png("a")
        for bad in [Data(), png.dropLast(3), Data("GIF89a".utf8) + png, Tablet.png("a", width: 9000), png + Data(count: RemarkableFolder.maxPicture)] {
            try tablet.write("pages/Plans/page-01.png", bad); try await nothing("not a whole picture")
        }
        // Links, and names that lead out.
        let secret = tablet.root.appending(path: "secret"), picture = tablet.root.appending(path: "pages/Plans/page-01.png")
        try Tablet.png("secret").write(to: secret)
        try FileManager.default.removeItem(at: picture)
        try FileManager.default.createSymbolicLink(at: picture, withDestinationURL: secret)
        try await nothing("a link")
        try FileManager.default.removeItem(at: picture)
        mkfifo(picture.path, 0o600)
        try await nothing("nor does it wait on a pipe")
        for (key, value) in [("id", "../pages/Plans"), ("id", ".."), ("file", "../raw/Plans.rmdoc"), ("file", "/etc/passwd"), ("path", ""), ("sha256", "x"), ("pages", "x")] {
            var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: tablet.root.appending(path: "manifest.json"))) as? [String: Any]), docs = try #require(list["documents"] as? [[String: Any]])
            docs[0][key] = value
            list["documents"] = docs
            try tablet.write(json: list, "manifest.json")
            try await nothing("\(key) \(value)")
        }
        // One bad entry doesn't take the rest along, and in the end it all arrives.
        var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: tablet.root.appending(path: "manifest.json"))) as? [String: Any])
        list["documents"] = [["id": 3], "x"] + (try #require(list["documents"] as? [Any]))
        try tablet.write(json: list, "manifest.json")
        #expect(await importer.run(logger: logger).made == 1)
    }

    @Test func aBrokenFileOfItsOwnDoesntKeepANotebookOut() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable), raw = "raw/Plans.rmdoc"
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a", "b"]))]
        try tablet.save()
        let whole = try Data(contentsOf: tablet.root.appending(path: raw))
        try tablet.write(raw, whole.dropLast(30))
        #expect(await importer.run(logger: logger).made == 2)
        try tablet.write(raw, whole)
        #expect(await importer.run(logger: logger).made == 0)
        // By the numbers of its pictures at first, and then as they are in it.
        #expect(try notes(parts) == ["Plans, page 1": "Says a\n", "Plans, page 2": "Says b\n"])
    }

    /// After a restore a device sends back a note of the page as it is, whose picture can't be read yet: it's put together with
    /// the page's when it can.
    @Test func aNoteSentBackWaitsForItsPage() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable), file = "pages/Plans/page-01.png"
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["aa"]))]
        try tablet.save()
        #expect(await importer.run(logger: logger).made == 1)
        try await parts.store.db.write { try $0.execute(sql: "INSERT INTO restored (start, after) VALUES (0, 0)") }
        tablet.notebooks[0].pages[0].ink = "aa bb"
        try tablet.save()
        let picture = Tablet.png("aa bb"), blob = try Blob.seal(picture), note = RecordRef(.note, .v7()), image = RecordRef(.attachment, .derived(from: note.id, "scan/image/\(Tablet.sha(picture))/0"))
        try tablet.write(file, Data())
        try await #require(parts.blobs).add(blob)
        let clock = HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "mac")
        _ = try parts.store.push([
            Op(actor: .user(device: "mac"), record: note, kind: .create(["kind": "handwritten", "title": "Mine", "body": "Mine.\n"]), clock: clock),
            Op(actor: .user(device: "mac"), record: image, kind: .create(["owner": .string(note.description), "blob": .string(blob.id), "key": .string(blob.key), "mime": "image/png", "size": .int(Int64(picture.count))]), clock: clock),
        ], as: .device(name: "mac", scope: .all))
        for _ in 0..<3 { await importer.run(logger: logger) }
        #expect(try notes(parts) == ["Plans": "Says aa\n", "Mine": "Mine.\n"] && scan(parts, "Mine")?.image == image.id)
        try tablet.write(file, picture)
        for _ in 0..<2 { await importer.run(logger: logger) }
        let left = try parts.store.allRecords().filter { $0.ref.type == .note && !$0.deleted }
        let texts = try left.flatMap { try [$0.fields["body"]?.string ?? ""] + parts.store.conflictCopies(of: $0.ref.id) }
        #expect(left.count == 1 && left[0].fields["title"] == "Mine" && texts.contains { $0.contains("Mine.") } && texts.contains { $0.contains("Says aa") }, "\(texts)")
    }

    /// A notebook that says it has no end of pages doesn't keep the next one out.
    @Test func anAbsurdNumberOfPagesIsLeft() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = ["A", "B", "C"].map { .init(path: $0, pages: Self.pages([$0])) }
        try tablet.save()
        for n in [Int.max, RemarkableFolder.maxPages] {
            var list = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: tablet.root.appending(path: "manifest.json"))) as? [String: Any]), docs = try #require(list["documents"] as? [[String: Any]])
            docs[1]["pages"] = n
            list["documents"] = docs
            try tablet.write(json: list, "manifest.json")
            await importer.run(logger: logger)
            #expect(try notes(parts) == ["A": "Says A\n", "C": "Says C\n"])
        }
    }

    /// How many spoilt files to try. New ones each time, so a fifth of them where the histories are fewer too (scripts/test-linux.sh).
    private static func spoilt(_ usual: Int) -> Int { ProcessInfo.processInfo.environment["BUREAU_CONVERGENCE_RUNS"] == nil ? usual : usual / 5 }

    @Test func brokenZipsAreRefused() throws {
        let folder = try #require(SafeFolder(FileManager.default.temporaryDirectory.path)), name = "bureau-zip-\(UUID().uuidString)"
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: url) }
        func open(_ data: Data) throws -> (digest: String?, notebook: RemarkableFolder.Notebook?)? {
            try data.write(to: url)
            return NotebookZip(try #require(folder.file([name]))).map { ($0.digest(), RemarkableFolder.notebook($0)) }
        }
        for isPacked in [false, true] {
            let book = Tablet.Notebook(path: "x", pages: Self.pages(["a", "b"]), isPacked: isPacked), whole = Tablet.zip(book)
            #expect(try open(whole)?.notebook?.pages == book.sorted.map(\.id) && open(whole)?.digest == Tablet.digest(book))
            for n in stride(from: 0, to: whole.count, by: 7) { #expect(try open(whole.prefix(n)) == nil) }
            // Any byte may be anything: it's read or it isn't, and never out of bounds.
            var rng = SystemRandomNumberGenerator()
            for _ in 0..<Self.spoilt(1500) {
                var bad = whole
                for _ in 0..<Int.random(in: 1...6, using: &rng) { bad[Int.random(in: 0..<whole.count, using: &rng)] = [0, 0xFF, .random(in: 0...255, using: &rng)].randomElement(using: &rng)! }
                _ = try open(bad)
            }
        }
        // A list of pages that's there and can't be read: then it isn't known where they go.
        let listed = Tablet.Notebook(path: "x", pages: Self.pages(["a", "b"]))
        var spoilt = Tablet.zip(listed)
        let at = try #require(spoilt.firstRange(of: Data("{\"cPages".utf8)))
        spoilt[at.lowerBound] = UInt8(ascii: "x")
        #expect(try open(spoilt) != nil && open(spoilt)?.notebook == nil)
        // The only written page torn out isn't one again.
        let torn = Self.pages(["a", nil]), book = try #require(try open(Tablet.zip(.init(path: "x", pages: torn, torn: [torn[0].id])))?.notebook)
        #expect(book.places.count == 1 && book.places[torn[0].id] == nil)
    }

    @Test func aPictureSaysWhereItsInkIs() throws {
        // Made by another PNG writer, with every filter and real compression: 64 by 48, black from (20, 18) to (43, 29).
        let real = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAEAAAAAwCAIAAAAuKetIAAAAcklEQVR42u3XQQ6AIAwEwFZ9OL4c+YLCwYbZhPs2MEmJXjw5TlTOEcVzttZKD3BVv4GAGGKIIYYYYoghhnhTxJl5r8hMh70R/6HDFOLxhFYNAPGnDH9LSkAMMcQQW6et0xD7E0MMMcQQQwwxxBBDDPHbPJ4hRYc0xQ1zAAAAAElFTkSuQmCC")), ink = try #require(PagePicture.ink(real))
        var expected = ScanInk(width: 4, height: 3)
        for x in 1...2 { expected.mark(x, 1) }
        #expect(ink == expected)
        #expect(PagePicture.ink(Tablet.png("")) == ScanInk(width: 10, height: 10) && PagePicture.ink(Tablet.png("a"))?.isBlank == false)
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<Self.spoilt(3000) {
            var bad = real
            for _ in 0..<Int.random(in: 1...4, using: &rng) { bad[Int.random(in: 24..<(real.count - 12), using: &rng)] = .random(in: 0...255, using: &rng) }
            _ = PagePicture.ink(bad)
        }
    }

    @Test func theCheckCountsAndKeepsNothing() throws {
        let pages = Self.pages(["one", "", "three"])
        tablet.notebooks = [.init(path: "Home/Plans", pages: Self.pages(["x"])), .init(path: "Work/Plans", pages: pages, torn: [pages[2].id]), .init(path: "Learn the basics", pages: Self.pages(["guide"]))]
        try tablet.save()
        let before = try FileManager.default.subpathsOfDirectory(atPath: tablet.root.path).sorted()
        let report = try RemarkableCheck.run(RemarkableSource(directory: tablet.root.path))
        for line in ["2\tnotebooks", "1\t  under a stand-in", "2\tpages that would come in", "2\t  with text", "0\tpages that failed", "0\tpages a second look", "1\tleft or incomplete: guides",
                     "1\tleft or incomplete: blank pages", "1\tleft or incomplete: pages torn out"] { #expect(report.contains(line), "\(line) in\n\(report)") }
        #expect(!report.contains("Plans") && !report.contains("Says"))
        #expect(try FileManager.default.subpathsOfDirectory(atPath: tablet.root.path).sorted() == before)
        try tablet.status("running")
        #expect(try RemarkableCheck.run(RemarkableSource(directory: tablet.root.path)).contains("at work"))
    }

    @Test func thereMustBeRoom() async throws {
        let parts = try parts(maxBytes: 200_000), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a", "b", "c", "d"]))]
        try tablet.save()
        let done = await importer.run(logger: logger)
        #expect(try done.made == 2 && notes(parts).count == 2 && parts.store.blobBytes() <= 200_000)
        // What takes no room still comes.
        for i in 1...4 { try tablet.write("pages/Plans/" + Tablet.file(i) + ".md", Data("Read again\n".utf8), age: 200) }
        #expect(await importer.run(logger: logger).texts == 2)
    }

    @Test func oneBadPageDoesntKeepOutTheRest() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable), now = Date()
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "A", pages: Self.pages(["a"])), .init(path: "Bad", pages: Self.pages(["b"])), .init(path: "C", pages: Self.pages(["c"]))]
        try tablet.save()
        try await parts.store.db.write { try $0.execute(sql: "CREATE TRIGGER bad BEFORE INSERT ON scan_page WHEN NEW.title = 'Bad' BEGIN SELECT RAISE(ABORT, 'no'); END") }
        #expect(await importer.run(logger: logger, now: now).made == 2)
        let bytes = try parts.store.blobBytes(), files = try BlobFiles(directory: folder.path)
        #expect(try files.all().count == 2, "no picture is left of a page that didn't come in")
        // Soon again, and then less often.
        #expect(await importer.run(logger: logger, now: now + 300).made == 0)
        #expect(try parts.store.blobBytes() == bytes && files.all().count == 2)
        try await parts.store.db.write { try $0.execute(sql: "DROP TRIGGER bad") }
        #expect(await importer.run(logger: logger, now: now + 600).made == 0)
        #expect(await importer.run(logger: logger, now: now + 900).made == 1)
        #expect(try files.all().count == 3)
    }

    /// It fails after it has replaced a notebook's pictures, and before it says so.
    @Test func aRunThatFailedHalfwayMixesNothingUp() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Home/Plans", pages: Self.pages(["bean pole", "shed roof", "pond"])), .init(path: "Work/Plans", pages: Self.pages(["desk"]))]
        try tablet.save()
        await importer.run(logger: logger)
        let seq = try parts.store.currentSeq(), before = try notes(parts)
        tablet.notebooks[0].pages.insert(.init(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, ink: "hedge"), at: 0)
        tablet.notebooks[0].pages.removeLast()
        try tablet.sync(diesAfter: 1)
        await importer.run(logger: logger)
        #expect(try parts.store.currentSeq() == seq && before.count == 4)
        #expect(try RemarkableCheck.run(RemarkableSource(directory: tablet.root.path)).contains("4\tleft or incomplete: pages waiting for the job's next good run"))
        try tablet.save()
        await importer.run(logger: logger)
        for note in try parts.store.allRecords() where note.ref.type == .note {
            let scan = try #require(Scan(note.fields["scan"])), ink = String(try #require(note.fields["body"]?.string).dropFirst(5).dropLast())
            #expect(try picture(parts, scan) == Tablet.png(ink), "\(ink)")
        }
        #expect(try notes(parts).values.contains("Says hedge\n"))
    }

    /// Cut off for good, it would keep everything waiting, and nobody would know.
    @Test func aJobAtWorkForHoursIsMentionedOnce() async throws {
        final class Said: @unchecked Sendable, LogHandler {
            var said: [String] = [], metadata: Logger.Metadata = [:], logLevel = Logger.Level.info
            subscript(metadataKey key: String) -> Logger.Metadata.Value? { get { metadata[key] } set { metadata[key] = newValue } }
            func log(event: LogEvent) { if event.level >= .warning { said.append("\(event.message) \(event.metadata ?? [:])") } }
        }
        let parts = try parts(), importer = try #require(parts.remarkable), said = Said(), logger = Logger(label: "test") { _ in said }, now = Date()
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        try tablet.save()
        try tablet.status("running")
        for hours in [0.0, 1] { await importer.run(logger: logger, now: now + hours * 3600) }
        #expect(said.said.isEmpty)
        for hours in [2.5, 3, 4] { await importer.run(logger: logger, now: now + hours * 3600) }
        #expect(said.said.count == 1 && said.said[0].contains("for hours") && !said.said[0].contains("Plans"))
        try tablet.status("ok", at: "2")
        #expect(await importer.run(logger: logger, now: now + 5 * 3600).made == 1)
    }

    /// Hashing a whole folder takes a while, and needn't be done twice for the same files.
    @Test func whatWasReadIsRemembered() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable), file = tablet.root.appending(path: "pages/Plans/page-01.png"), raw = tablet.root.appending(path: "raw/Plans.rmdoc")
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        try tablet.save()
        // A look that ends early.
        try await parts.store.db.write { try $0.execute(sql: "CREATE TRIGGER bad BEFORE INSERT ON scan_book BEGIN SELECT RAISE(ABORT, 'no'); END") }
        await importer.run(logger: logger)
        let kept = await importer.memory
        #expect(kept.pictures.count == 1 && kept.raw.count == 1)
        try await parts.store.db.write { try $0.execute(sql: "DROP TRIGGER bad") }

        // Neither is what it should be, and they stay so while nobody touches them.
        var memory = RemarkableFolder.Memory()
        func swap(_ url: URL, _ data: Data) throws {
            let handle = try FileHandle(forWritingTo: url), date = Date(timeIntervalSince1970: 1_780_000_000)
            try handle.write(contentsOf: data); try handle.truncate(atOffset: UInt64(data.count)); try handle.close()
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        }
        let picture = try Data(contentsOf: file), zip = try Data(contentsOf: raw)
        try swap(file, Data(count: picture.count)); try swap(raw, Data(count: zip.count))
        let reader = try RemarkableFolder(RemarkableSource(directory: tablet.root.path))
        #expect(try reader.read(&memory).found.isEmpty)
        #expect(memory.pictures.count == 1 && memory.raw.count == 1)
        try swap(file, picture); try swap(raw, zip)
        #expect(try reader.read(&memory).found.isEmpty, "it didn't look again")
        try tablet.write("pages/Plans/page-01.png", picture); try tablet.write("raw/Plans.rmdoc", zip)
        let found = try reader.read(&memory).found
        #expect(found.count == 1 && found[0].book.own != nil)
    }

    @Test func aRunThatBeganMeanwhileIsNoticed() throws {
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        try tablet.save()
        let folder = try RemarkableFolder(RemarkableSource(directory: tablet.root.path)), before = try folder.moment()
        #expect(try folder.moment() == before)
        try tablet.status("ok", at: "other")
        #expect(try folder.moment() != before)
        try tablet.status("running")
        #expect(throws: RemarkableFolder.Trouble.busy) { try folder.moment() }
    }

    @Test func settings() throws {
        let key = folder.path + ".key"
        _ = try KeyRing.generateKey(at: key)
        defer { try? FileManager.default.removeItem(atPath: key) }
        #expect(try ServerConfig.fromEnvironment(["BUREAU_KEY_FILE": key, "BUREAU_REMARKABLE": ""]).remarkable == nil)
        let source = try #require(try ServerConfig.fromEnvironment(["BUREAU_KEY_FILE": key, "BUREAU_REMARKABLE": "/x", "BUREAU_REMARKABLE_READER": "", "BUREAU_REMARKABLE_SKIP": "Work/A, /B/,"]).remarkable)
        #expect(source.directory == "/x" && source.reader == "an agent" && source.skip == [["Work", "A"], ["B"]])
    }
}
