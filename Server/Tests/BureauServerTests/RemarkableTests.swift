import BureauCore
@testable import BureauEngine
@testable import BureauServerKit
import Crypto
import Foundation
import Logging
import Testing

/// A made-up folder of the shape the other job writes.
final class Tablet {
    struct Page {
        var id = UUID()
        var ink: String?
        var text: String?
        var written = "2026-12-07", isDeleted = false
        var sha: String { Blob.hex(SHA256.hash(data: Data((ink ?? "").utf8))) }
    }
    struct Notebook {
        var id = UUID()
        var path: String
        var pages: [Page]
        var status: String?
        var compresses = false, failed = false
        var name: String { path.split(separator: "/").last.map(String.init) ?? "" }
        /// As they're numbered: by the names of their files.
        var numbered: [Page] { pages.filter { $0.ink != nil }.sorted { $0.id.uuidString.lowercased() < $1.id.uuidString.lowercased() } }
    }

    let root = FileManager.default.temporaryDirectory.appending(path: "bureau-tablet-\(UUID().uuidString)")
    var notebooks: [Notebook] = []
    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ path: String, _ data: Data, age: TimeInterval = 600) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date() - age], ofItemAtPath: url.path)
    }
    func write(json: Any, _ path: String) throws { try write(path, JSONSerialization.data(withJSONObject: json)) }
    func status(_ s: String, at: String = "1") throws { try write(json: ["status": s, "at": at], "last-run.json") }

    func save() throws {
        var documents: [[String: Any]] = [], transcripts: [String: Any] = [:]
        for n in notebooks {
            let zip = Self.zip(n), pages = n.numbered
            try write("raw/\(n.name).rmdoc", zip)
            var d: [String: Any] = ["id": n.name, "file": n.name + ".rmdoc", "sha256": Blob.hex(SHA256.hash(data: zip)), "path": n.path, "first_seen": "2026-12-01T08:00:00+00:00", "pages": pages.count, "strokes": 100]
            if n.failed { d["render_error"] = "no" }
            d["page_records"] = pages.enumerated().map { ["page": $0 + 1, "sha256": $1.sha, "content_date": $1.written, "strokes": $1.ink == "" ? 0 : 50] as [String: Any] }
            documents.append(d)
            for (i, p) in pages.enumerated() {
                let file = "pages/\(n.name)/page-\(i < 9 ? "0" : "")\(i + 1)"
                try write(file + ".png", Self.png(p.ink ?? ""))
                var t: [String: Any] = ["doc": n.name, "page": i + 1, "status": n.status ?? "pending", "page_sha": p.sha, "content_date": p.written]
                if let text = p.text { (t["status"], t["transcribed_sha"], t["file"]) = ("transcribed", p.sha, file + ".md"); try write(file + ".md", Data(text.utf8)) }
                transcripts["\(n.name)#\(i + 1)"] = t
            }
        }
        try write(json: ["documents": documents, "synced_at": "2026-12-07T09:00:00Z"], "manifest.json")
        try write(json: transcripts, "transcripts.json")
        try status("ok")
    }

    static func big(_ n: Int) -> [UInt8] { [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: n >> $0) } }

    /// Shaped like one as far as anything here looks.
    static func png(_ ink: String, width: Int = 1404) -> Data {
        let head: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]
        let tail: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
        var out = Data(head)
        out += Data(big(width))
        out += Data(big(1872))
        out += Data([8, 0, 0, 0, 0, 0, 0, 0, 0])
        out += Data(ink.utf8)
        out += Data(repeating: 1, count: 40)
        out += Data(tail)
        return out
    }

    static func zip(_ n: Notebook) -> Data {
        let id = n.id.uuidString.lowercased()
        let list = n.pages.map { p -> [String: Any] in p.isDeleted ? ["id": p.id.uuidString.lowercased(), "deleted": ["timestamp": "1:2", "value": 1]] : ["id": p.id.uuidString.lowercased()] }
        var members = [("\(id).content", try! JSONSerialization.data(withJSONObject: ["cPages": ["pages": list]]), n.compresses ? 8 : 0)]
        for p in n.pages { if let ink = p.ink { members.append(("\(id)/\(p.id.uuidString.lowercased()).rm", Data(ink.utf8), 0)) } }
        func little(_ v: Int, _ bytes: Int) -> [UInt8] { (0..<bytes).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        var out = Data(), list2 = Data()
        for (name, data, method) in members {
            var common = Data()
            for (value, size) in [(20, 2), (0, 2), (method, 2), (0, 4), (0, 4), (data.count, 4), (data.count, 4), (name.utf8.count, 2), (0, 2)] { common += Data(little(value, size)) }
            list2 += Data(little(0x0201_4B50, 4)) + Data(little(20, 2)) + common
            for (value, size) in [(0, 2), (0, 2), (0, 2), (0, 4), (out.count, 4)] { list2 += Data(little(value, size)) }
            list2 += Data(name.utf8)
            out += Data(little(0x0403_4B50, 4)) + common
            out += Data(name.utf8) + data
        }
        let sizes = (list: list2.count, start: out.count)
        out += list2
        for (value, size) in [(0x0605_4B50, 4), (0, 4), (members.count, 2), (members.count, 2), (sizes.list, 4), (sizes.start, 4), (0, 2)] { out += Data(little(value, size)) }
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
    static func pages(_ inks: [String?], text: Bool = true) -> [Tablet.Page] {
        inks.enumerated().map { i, ink in
            Tablet.Page(id: UUID(uuidString: "\(9 - i)0000000-0000-4000-8000-\(UUID().uuidString.suffix(12))")!, ink: ink, text: text ? ink.map { "Says \($0)\n" } : nil)
        }
    }

    @Test func pagesArriveAsNotes() async throws {
        let parts = try parts(skip: ["Work/Secret", " Lists/"]), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        var pages = Self.pages(["one", nil, "three", "four"])
        pages[3].isDeleted = true
        tablet.notebooks = [
            .init(path: "Journal/Letters", pages: pages), .init(path: "Single", pages: Self.pages(["alone"])),
            .init(path: "trash/Old", pages: Self.pages(["old"])), .init(path: "Guide", pages: Self.pages(["stock"], text: false), status: "skipped-stock"),
            .init(path: "Blank", pages: Self.pages([""])), .init(path: "Empty", pages: Self.pages(["specks"], text: false), status: "skipped-empty"),
            .init(path: "Work/Secret/Plans", pages: Self.pages(["secret"])), .init(path: "Work/Secretary", pages: Self.pages(["seen"])), .init(path: "Lists/Shopping", pages: Self.pages(["milk"])),
            .init(path: "Packed", pages: Self.pages(["p1", "p2"]), compresses: true), .init(path: "Undrawn", pages: Self.pages(["x"]), failed: true),
        ]
        try tablet.save()
        let done = await importer.run(logger: logger)
        // The third is its third though it's the first of its files. Packed's own order can't be read, so it's by number.
        let expected = ["Letters, page 1": "Says one\n", "Letters, page 3": "Says three\n", "Single": "Says alone\n", "Secretary": "Says seen\n", "Packed, page 1": "Says p2\n", "Packed, page 2": "Says p1\n"]
        #expect(try notes(parts) == expected && done.made == 6 && done.images == 6 && done.texts == 6)
        let note = try #require(try parts.store.allRecords().first { $0.fields["title"] == "Letters, page 3" }), scan = try #require(Scan(note.fields["scan"]))
        #expect(scan.from == "reMarkable" && scan.document == "Letters" && scan.folder == ["Journal"] && scan.pages == 3 && scan.reader == "scribe" && scan.written == "2026-12-07")
        #expect(await parts.notifier.seq == (try parts.store.currentSeq()))

        // Only ciphertext is on the disk, and the note's key opens it.
        let image = try #require(try parts.store.record(RecordRef(.attachment, scan.image))), id = try #require(image.fields["blob"]?.string)
        let bytes = try Data(contentsOf: #require(BlobFiles(directory: folder.path).path(id)))
        #expect(try Blob.open(bytes, id: id, key: #require(image.fields["key"]?.string)) == Tablet.png("three") && bytes.count == (image.fields["size"]?.int).map { Int($0) + Blob.overhead })

        // Again, on this server and on another started on the same data.
        let seq = try parts.store.currentSeq(), other = try self.parts(skip: ["Work/Secret", "Lists"])
        #expect(await importer.run(logger: logger) == ScanChanges())
        #expect(await other.remarkable?.run(logger: logger) == ScanChanges())
        #expect(try parts.store.currentSeq() == seq)

        // A page added in front moves every number, and no note but the names.
        tablet.notebooks[0].pages.insert(.init(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!, ink: "zero", text: "Says zero\n"), at: 0)
        try tablet.save()
        #expect(await importer.run(logger: logger).made == 1)
        #expect(try notes(parts).filter { $0.key.hasPrefix("Letters") } == ["Letters, page 1": "Says zero\n", "Letters, page 2": "Says one\n", "Letters, page 4": "Says three\n"])

        // Gone from the tablet, they stay.
        tablet.notebooks = []
        try tablet.save()
        #expect(await importer.run(logger: logger) == ScanChanges())
        #expect(try notes(parts).count == 7)
    }

    @Test func aTranscriptIsTakenOnlyForThePageAsItIs() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        try tablet.save()
        // Of an earlier version.
        try tablet.write(json: ["Plans#1": ["doc": "Plans", "page": 1, "status": "transcribed", "page_sha": tablet.notebooks[0].pages[0].sha, "transcribed_sha": String(repeating: "0", count: 64)]], "transcripts.json")
        await importer.run(logger: logger)
        #expect(try notes(parts) == ["Plans": ""])
        // Being written right now.
        try tablet.save()
        try tablet.write("pages/Plans/page-01.md", Data("Says".utf8), age: 5)
        #expect(await importer.run(logger: logger).texts == 0)
        try tablet.write("pages/Plans/page-01.md", Data("Says".utf8), age: -5)
        #expect(await importer.run(logger: logger).texts == 0, "by a clock that's ahead")
        try tablet.save()
        #expect(await importer.run(logger: logger).texts == 1)
        #expect(try notes(parts) == ["Plans": "Says a\n"])
        // Not text at all.
        tablet.notebooks[0].pages[0].ink = "b"
        try tablet.save()
        try tablet.write("pages/Plans/page-01.md", Data([0xFF, 0xFE, 0x00]))
        let done = await importer.run(logger: logger)
        #expect(done.images == 1 && done.texts == 0)
    }

    @Test func whatIsHalfWrittenOrHostileWaits() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(await importer.run(logger: logger) == ScanChanges(), "no folder")
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        func nothing(_ why: Comment) async throws {
            await importer.run(logger: logger)
            #expect(try notes(parts).isEmpty, why)
            try tablet.save()
        }
        try tablet.save()
        for status in ["running", "", "else"] { try tablet.status(status); try await nothing("not settled") }
        for file in ["last-run.json", "manifest.json", "transcripts.json"] {
            for bad in ["{\"documents\": [", "", "[1]", String(repeating: "[", count: 100_000)] { try tablet.write(file, Data(bad.utf8)); try await nothing("bad \(file)") }
            try tablet.write(file, Data(count: RemarkableFolder.maxJSON + 1)); try await nothing("too large")
        }
        try tablet.write("raw/Plans.rmdoc", Tablet.zip(.init(path: "Plans", pages: Self.pages(["other"])))); try await nothing("not the one in the list")
        let png = Tablet.png("a")
        for bad in [Data(), png.dropLast(3), Data("GIF89a".utf8) + png, Tablet.png("a", width: 9000), png + Data(count: RemarkableFolder.maxPicture)] {
            try tablet.write("pages/Plans/page-01.png", bad); try await nothing("not a whole picture")
        }
        // Links, and names that lead out.
        let secret = tablet.root.appending(path: "secret")
        try Tablet.png("secret").write(to: secret)
        let picture = tablet.root.appending(path: "pages/Plans/page-01.png")
        try FileManager.default.removeItem(at: picture)
        try FileManager.default.createSymbolicLink(at: picture, withDestinationURL: secret)
        await importer.run(logger: logger)
        #expect(try notes(parts).isEmpty)
        try FileManager.default.removeItem(at: picture)
        mkfifo(picture.path, 0o600)
        await importer.run(logger: logger)
        #expect(try notes(parts).isEmpty, "nor does it wait on a pipe")
        try FileManager.default.removeItem(at: picture)
        try tablet.save()
        for (key, value) in [("id", "../pages/Plans"), ("id", ".."), ("file", "../raw/Plans.rmdoc"), ("file", "/etc/passwd"), ("path", ""), ("page_records", "x")] {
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

    @Test func brokenZipsAreRefused() throws {
        let folder = try #require(SafeFolder(FileManager.default.temporaryDirectory.path)), whole = Tablet.zip(.init(path: "x", pages: Self.pages(["a", "b"]))), name = "bureau-zip-\(UUID().uuidString)"
        let url = FileManager.default.temporaryDirectory.appending(path: name)
        defer { try? FileManager.default.removeItem(at: url) }
        func open(_ data: Data) throws -> RemarkableFolder.Notebook? {
            try data.write(to: url)
            return StoredZip(try #require(folder.file([name]))).flatMap(RemarkableFolder.notebook)
        }
        #expect(try open(whole)?.pages.count == 2)
        // The only written page torn out isn't one again.
        var torn = Self.pages(["a", nil])
        torn[0].isDeleted = true
        #expect(try open(Tablet.zip(.init(path: "x", pages: torn)))?.places.count == 1)
        #expect(try open(Tablet.zip(.init(path: "x", pages: torn)))?.places[torn[0].id] == nil)
        for n in stride(from: 0, to: whole.count, by: 7) { #expect(try open(whole.prefix(n)) == nil) }
        // Any byte may be anything: it's read or it isn't, and never out of bounds.
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var bad = whole
            for _ in 0..<Int.random(in: 1...6, using: &rng) { bad[Int.random(in: whole.count - 400..<whole.count, using: &rng)] = [0, 0xFF, .random(in: 0...255, using: &rng)].randomElement(using: &rng)! }
            _ = try open(bad)
        }
    }

    @Test func thereMustBeRoom() async throws {
        let parts = try parts(maxBytes: 300), importer = try #require(parts.remarkable)
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a", "b", "c", "d"]))]
        try tablet.save()
        let done = await importer.run(logger: logger)
        #expect(try done.made == 2 && notes(parts).count == 2 && parts.store.blobBytes() <= 300)
        // What takes no room still comes.
        for i in 0..<4 { tablet.notebooks[0].pages[i].text = "Read again\n" }
        try tablet.save()
        #expect(await importer.run(logger: logger).texts == 2)
    }

    @Test func oneBadPageDoesntKeepOutTheRest() async throws {
        let parts = try parts(), importer = try #require(parts.remarkable), now = Date()
        defer { try? FileManager.default.removeItem(at: folder) }
        tablet.notebooks = [.init(path: "A", pages: Self.pages(["a"])), .init(path: "Bad", pages: Self.pages(["b"])), .init(path: "C", pages: Self.pages(["c"]))]
        try tablet.save()
        try await parts.store.db.write { try $0.execute(sql: "CREATE TRIGGER bad BEFORE INSERT ON scan_page WHEN NEW.title = 'Bad' BEGIN SELECT RAISE(ABORT, 'no'); END") }
        #expect(await importer.run(logger: logger, now: now).made == 2)
        let bytes = try parts.store.blobBytes()
        await importer.run(logger: logger, now: now + 300)
        #expect(try parts.store.blobBytes() == bytes, "not a picture every few minutes")
        try await parts.store.db.write { try $0.execute(sql: "DROP TRIGGER bad") }
        #expect(await importer.run(logger: logger, now: now + 90_000).made == 1)
    }

    @Test func aRunThatBeganMeanwhileIsNoticed() throws {
        tablet.notebooks = [.init(path: "Plans", pages: Self.pages(["a"]))]
        try tablet.save()
        let folder = try RemarkableFolder(RemarkableSource(directory: tablet.root.path)), before = try folder.moment()
        #expect(try folder.moment() == before)
        try tablet.status("ok", at: "2")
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
