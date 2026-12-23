import BureauCore
import BureauEngine
import Crypto
import Foundation

/// The folder of tablet pages the importer reads: where, and what to say about it.
public struct RemarkableSource: Sendable {
    public var directory: String
    /// Shown as who read the handwriting.
    public var reader: String
    /// Paths on the tablet to leave out, with everything in them.
    public var skip: [[String]]
    /// How long a transcript, which can be written at any time, must have been left alone to be whole.
    public var settling: TimeInterval = 60

    public init(directory: String, reader: String? = nil, skip: [String] = []) {
        self.directory = directory
        self.reader = reader.flatMap { $0.isEmpty ? nil : $0 } ?? "an agent"
        self.skip = skip.map(Self.parts).filter { !$0.isEmpty }
    }

    static func parts(_ path: String) -> [String] {
        path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    func skips(_ path: [String]) -> Bool { skip.contains { path.starts(with: $0) } }
}

/// Another job writes the folder, in place and at any time, from things that came off a tablet. So nothing in it is taken at
/// its word: names are checked before they're part of a path, links aren't followed, sizes are limited, and what's half
/// written or makes no sense is left for the next time.
struct RemarkableFolder {
    static let maxJSON = 4 << 20, maxNotebook = 500 << 20, maxPicture = 10 << 20, maxTranscript = 256 << 10
    static let maxPages = 20_000

    enum Trouble: Error { case missing, busy, unreadable }

    /// A page worth looking at, and where its files are.
    struct Candidate: Sendable {
        var page: ScanPage
        var picture: [String]
        /// nil: this version of it hasn't been read.
        var transcript: [String]?
    }

    /// What was found, all of it from one moment between two runs of the other job.
    struct Reading: Sendable {
        var pages: [Candidate] = []
        /// Notebooks that couldn't be read or didn't match the list.
        var unread = 0
        let moment: Moment
    }

    /// The other job writes these three first, last or both, so while they stay as they were, so does the rest.
    struct Moment: Sendable, Equatable { let run: Data, files: [FileMark] }

    /// A notebook's own pages: their ids in the order of their numbers in the list, and their places in the notebook.
    struct Notebook: Sendable { var id: UUID, pages: [UUID], places: [UUID: Int], count: Int }
    typealias Notebooks = [String: (mark: FileMark, sha: String, notebook: Notebook?)]

    let source: RemarkableSource
    private let root: SafeFolder

    init(_ source: RemarkableSource) throws {
        self.source = source
        guard let root = SafeFolder(source.directory) else { throw Trouble.missing }
        self.root = root
    }

    func moment() throws -> Moment {
        guard let run = root.file(["last-run.json"])?.whole(limit: 64 << 10), let status = try? JSONDecoder().decode(LastRun.self, from: run).status else { throw Trouble.unreadable }
        guard ["ok", "partial", "error"].contains(status) else { throw Trouble.busy }
        let files = try ["manifest.json", "transcripts.json"].map { name in
            guard let mark = root.file([name])?.mark else { throw Trouble.unreadable }
            return mark
        }
        return Moment(run: run, files: files)
    }

    /// - Parameter known: notebooks read before, which needn't be again while their files stay the same.
    func read(known: inout Notebooks, now: Date = Date()) throws -> Reading {
        let moment = try moment()
        guard !isFresh(moment.files[1], now) else { throw Trouble.busy }
        guard let list = root.file(["manifest.json"])?.whole(limit: Self.maxJSON), let documents = try? JSONDecoder().decode(Manifest.self, from: list).documents,
              let read = root.file(["transcripts.json"])?.whole(limit: Self.maxJSON), let transcripts = try? JSONDecoder().decode([String: Lossy<Transcript>].self, from: read)
        else { throw Trouble.unreadable }

        var out = Reading(moment: moment), seen: Set<[UUID]> = [], still: Set<String> = []
        for case let d? in documents.map(\.value) {
            let path = RemarkableSource.parts(d.path)
            // Failing to draw it may have left pictures of how it was.
            guard let name = path.last, path.count <= 50, path[0] != "trash", !source.skips(path), d.strokes != false, !d.failed, SafeFolder.isName(d.id) else { continue }
            let records = d.page_records.compactMap(\.value)
                .filter { r in r.page > 0 && Blob.isValidID(r.sha256) && r.strokes != false && !(transcripts["\(d.id)#\(r.page)"]?.value?.skips(r.sha256) ?? false) }
            if records.isEmpty { continue }
            still.insert(d.file)
            guard let notebook = notebook(d, &known) else { out.unread += 1; continue }
            for r in records where r.page <= notebook.pages.count && out.pages.count < Self.maxPages {
                let id = notebook.pages[r.page - 1]
                // Not in the notebook any more: torn out.
                guard let place = notebook.places[id], seen.insert([notebook.id, id]).inserted else { continue }
                let file = "page-\(r.page < 10 ? "0" : "")\(r.page)", t = transcripts["\(d.id)#\(r.page)"]?.value
                let isRead = t.map { $0.status == "transcribed" && $0.doc == d.id && $0.page == r.page && $0.transcribed_sha == r.sha256 } ?? false
                out.pages.append(Candidate(
                    page: ScanPage(document: notebook.id, page: id, hash: r.sha256, from: "reMarkable", name: Self.tidy(name), folder: path.dropLast().map(Self.tidy),
                                   place: place, places: notebook.count, firstSeen: String(d.first_seen?.prefix(10) ?? ""), written: r.content_date.flatMap { Schema.isDay($0) ? $0 : nil },
                                   reader: source.reader),
                    picture: ["pages", d.id, file + ".png"], transcript: isRead ? ["pages", d.id, file + ".md"] : nil))
            }
        }
        known = known.filter { still.contains($0.key) }
        guard try self.moment() == moment else { throw Trouble.busy }
        return out
    }

    /// What a page says, unless it's being written.
    func transcript(_ path: [String], now: Date = Date()) -> String? {
        guard let file = root.file(path), !isFresh(file.mark, now), let data = file.whole(limit: Self.maxTranscript), let text = String(data: data, encoding: .utf8) else { return nil }
        return text.replacingOccurrences(of: "\r\n", with: "\n").filter { $0 != "\0" && $0 != "\u{FEFF}" }
    }

    func picture(_ path: [String]) -> (data: Data, width: Int, height: Int)? {
        guard let data = root.file(path)?.whole(limit: Self.maxPicture), let size = Self.pngSize(data) else { return nil }
        return (data, size.width, size.height)
    }

    /// Either way: the other job's clock may be a little ahead.
    private func isFresh(_ mark: FileMark, _ now: Date) -> Bool { abs(now.timeIntervalSince1970 - Double(mark.modified) / 1e9) < source.settling }

    /// On one line, and not absurdly long.
    private static func tidy(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }).prefix(255))
    }

    /// The size of a whole PNG, or nil for anything else.
    static func pngSize(_ data: Data) -> (width: Int, height: Int)? {
        let b = [UInt8](data.prefix(24)), end: [UInt8] = [0, 0, 0, 0, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82]
        guard data.count > 57, b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13, 0x49, 0x48, 0x44, 0x52]), data.suffix(12).elementsEqual(end) else { return nil }
        func number(_ i: Int) -> Int { b[i..<i + 4].reduce(0) { $0 << 8 | Int($1) } }
        let size = (width: number(16), height: number(20))
        // A device has to unpack it.
        guard (1...8192).contains(size.width), (1...8192).contains(size.height), size.width * size.height <= 25_000_000 else { return nil }
        return size
    }

    // MARK: Notebooks

    private func notebook(_ d: Manifest.Document, _ known: inout Notebooks) -> Notebook? {
        guard SafeFolder.isName(d.file), Blob.isValidID(d.sha256), let file = root.file(["raw", d.file]), file.mark.size <= Self.maxNotebook else { return nil }
        if let k = known[d.file], k.mark == file.mark, k.sha == d.sha256 { return k.notebook }
        // The list goes with this very file, or its numbers would be other pages'.
        var hash = SHA256(), at = 0
        while at < file.mark.size {
            guard let piece = file.read(at, min(1 << 20, file.mark.size - at)) else { return nil }
            hash.update(data: piece)
            at += piece.count
        }
        guard file.isUnchanged else { return nil }
        guard Blob.hex(hash.finalize()) == d.sha256 else { known[d.file] = (file.mark, d.sha256, nil); return nil }
        let notebook = StoredZip(file).flatMap(Self.notebook)
        guard file.isUnchanged else { return nil }
        known[d.file] = (file.mark, d.sha256, notebook)
        return notebook
    }

    static func notebook(_ zip: StoredZip) -> Notebook? {
        let names = zip.entries.map(\.name).filter { $0.hasSuffix(".rm") }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let ids = names.compactMap { name -> (UUID, UUID)? in
            let parts = name.dropLast(3).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let d = UUID(uuidString: String(parts[0])), let p = UUID(uuidString: String(parts[1])) else { return nil }
            return (d, p)
        }
        // Any that isn't a page would shift the numbers of the rest.
        guard let id = ids.first?.0, ids.count == names.count, ids.allSatisfy({ $0.0 == id }), Set(ids.map(\.1)).count == ids.count else { return nil }
        let pages = ids.map(\.1)
        let content = zip.entries.first { $0.name.hasSuffix(".content") && UUID(uuidString: String($0.name.dropLast(8))) == id }
        // Its own list, unless that's of other pages altogether. One that has them only as deleted is right: they're torn out.
        if let list = content.flatMap({ zip.data($0, limit: maxJSON) }).flatMap({ try? JSONDecoder().decode(Content.self, from: $0) }), !list.all.isDisjoint(with: pages) {
            let order = list.order
            return Notebook(id: id, pages: pages, places: Dictionary(order.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { a, _ in a }), count: order.count)
        }
        return Notebook(id: id, pages: pages, places: Dictionary(uniqueKeysWithValues: pages.enumerated().map { ($1, $0 + 1) }), count: pages.count)
    }

    // MARK: What the files hold

    private struct LastRun: Decodable { let status: String }

    /// nil for one that doesn't fit, rather than losing them all.
    struct Lossy<T: Decodable & Sendable>: Decodable, Sendable {
        let value: T?
        init(from decoder: any Decoder) throws { value = try? T(from: decoder) }
    }

    struct Manifest: Decodable {
        let documents: [Lossy<Document>]

        struct Page: Decodable, Sendable { let page: Int, sha256: String, content_date: String?, strokes: Bool?
            enum CodingKeys: CodingKey { case page, sha256, content_date, strokes }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                (page, sha256) = (try c.decode(Int.self, forKey: .page), try c.decode(String.self, forKey: .sha256))
                (content_date, strokes) = (try? c.decode(String.self, forKey: .content_date), Manifest.any(c, .strokes))
            }
        }

        struct Document: Decodable, Sendable {
            let id: String, file: String, sha256: String, path: String, first_seen: String?, strokes: Bool?, failed: Bool, page_records: [Lossy<Page>]
            enum CodingKeys: CodingKey { case id, file, sha256, path, first_seen, strokes, render_error, page_records }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                (id, file) = (try c.decode(String.self, forKey: .id), try c.decode(String.self, forKey: .file))
                (sha256, path) = (try c.decode(String.self, forKey: .sha256), try c.decode(String.self, forKey: .path))
                (first_seen, strokes) = (try? c.decode(String.self, forKey: .first_seen), Manifest.any(c, .strokes))
                failed = c.contains(.render_error) && (try? c.decodeNil(forKey: .render_error)) != true && (try? c.decode(Bool.self, forKey: .render_error)) != false
                page_records = try c.decode([Lossy<Page>].self, forKey: .page_records)
            }
        }

        /// Whether there are any, from a count or a yes or no. nil when it doesn't say.
        static func any<K>(_ c: KeyedDecodingContainer<K>, _ key: K) -> Bool? { (try? c.decode(Bool.self, forKey: key)) ?? (try? c.decode(Double.self, forKey: key)).map { $0 > 0 } }
    }

    struct Transcript: Decodable, Sendable {
        let doc: String, page: Int, status: String, page_sha: String?, transcribed_sha: String?
        /// A guide that came with the tablet, or a page with nothing on it, unless there is by now.
        func skips(_ sha: String) -> Bool { status == "skipped-stock" || (status.hasPrefix("skipped") && (page_sha ?? sha) == sha) }
    }

    /// The notebook's own list of its pages.
    private struct Content: Decodable {
        let order: [UUID], all: Set<UUID>
        private enum CodingKeys: CodingKey { case cPages, pages }
        private struct Pages: Decodable { let pages: [Lossy<Page>] }
        private struct Page: Decodable, Sendable {
            let id: String, isDeleted: Bool
            enum CodingKeys: CodingKey { case id, deleted }
            struct Mark: Decodable { let value: Int }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                id = try c.decode(String.self, forKey: .id)
                isDeleted = (try? c.decode(Mark.self, forKey: .deleted)).map { $0.value != 0 } ?? (try? c.decode(Bool.self, forKey: .deleted)) ?? ((try? c.decode(Int.self, forKey: .deleted)) ?? 0 != 0)
            }
        }
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            if let new = try? c.decode(Pages.self, forKey: .cPages) {
                let pages = new.pages.compactMap(\.value)
                order = pages.filter { !$0.isDeleted }.compactMap { UUID(uuidString: $0.id) }
                all = Set(pages.compactMap { UUID(uuidString: $0.id) })
            } else {
                order = try c.decode([String].self, forKey: .pages).compactMap(UUID.init(uuidString:))
                all = Set(order)
            }
        }
    }
}

/// Which version of a file it is, as far as the disk can say.
struct FileMark: Sendable, Equatable { let device: UInt64, inode: UInt64, size: Int, modified: Int64 }

/// A folder whose files are opened one name at a time, never through a link, so nothing outside it can be reached.
final class SafeFolder {
    private let fd: Int32

    /// The folder itself may be a link: that's the owner's doing.
    init?(_ path: String) {
        fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        if fd < 0 { return nil }
    }
    deinit { close(fd) }

    static func isName(_ s: String) -> Bool { !s.isEmpty && s != "." && s != ".." && s.utf8.count <= 255 && !s.utf8.contains(0) && !s.utf8.contains(UInt8(ascii: "/")) }

    func file(_ path: [String]) -> SafeFile? {
        guard !path.isEmpty, path.allSatisfy(Self.isName) else { return nil }
        var at = fd
        defer { if at != fd { close(at) } }
        for name in path.dropLast() {
            let next = openat(at, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { return nil }
            if at != fd { close(at) }
            at = next
        }
        // Not blocking, or opening a pipe would wait for someone to write in it.
        let file = openat(at, path.last!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        return file < 0 ? nil : SafeFile(file)
    }
}

final class SafeFile {
    private let fd: Int32
    let mark: FileMark

    fileprivate init?(_ fd: Int32) {
        guard let mark = Self.mark(fd) else { close(fd); return nil }
        (self.fd, self.mark) = (fd, mark)
    }
    deinit { close(fd) }

    /// nil for what isn't an ordinary file.
    private static func mark(_ fd: Int32) -> FileMark? {
        var s = stat()
        guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG else { return nil }
        #if canImport(Darwin)
        let time = s.st_mtimespec
        #else
        let time = s.st_mtim
        #endif
        return FileMark(device: UInt64(truncatingIfNeeded: s.st_dev), inode: UInt64(s.st_ino), size: Int(s.st_size), modified: Int64(time.tv_sec) &* 1_000_000_000 &+ Int64(time.tv_nsec))
    }

    var isUnchanged: Bool { Self.mark(fd) == mark }

    /// Exactly those bytes, or nil.
    func read(_ offset: Int, _ count: Int) -> Data? {
        guard offset >= 0, count >= 0, count <= mark.size, offset <= mark.size - count else { return nil }
        var data = Data(count: count), done = 0
        while done < count {
            let n = data.withUnsafeMutableBytes { pread(fd, $0.baseAddress! + done, count - done, off_t(offset + done)) }
            guard n > 0 else { return nil }
            done += n
        }
        return data
    }

    /// All of it, if it isn't too large and stayed the same meanwhile.
    func whole(limit: Int) -> Data? {
        guard mark.size <= limit, let data = read(0, mark.size), isUnchanged else { return nil }
        return data
    }
}

/// The names in a zip, and the members that are stored as they are, which is how the tablet's notebooks are made.
struct StoredZip {
    struct Entry { let name: String, method: Int, flags: Int, size: Int, offset: Int }
    private let file: SafeFile
    let entries: [Entry]

    init?(_ file: SafeFile) {
        let tail = min(file.mark.size, 65_557), start = file.mark.size - tail
        guard tail >= 22, let end = file.read(start, tail).map([UInt8].init), let at = stride(from: tail - 22, through: 0, by: -1).first(where: { Self.number(end, $0, 4) == 0x0605_4B50 && Self.number(end, $0 + 20, 2) == tail - $0 - 22 }) else { return nil }
        let count = Self.number(end, at + 10, 2), size = Self.number(end, at + 12, 4), offset = Self.number(end, at + 16, 4)
        // As many as that mean a larger format.
        guard count < 0xFFFF, size <= 8 << 20, offset + size <= start + at, let list = file.read(offset, size).map([UInt8].init) else { return nil }
        var i = 0, out: [Entry] = []
        for _ in 0..<count {
            guard i + 46 <= list.count, Self.number(list, i, 4) == 0x0201_4B50 else { return nil }
            let name = Self.number(list, i + 28, 2), next = i + 46 + name + Self.number(list, i + 30, 2) + Self.number(list, i + 32, 2)
            guard next <= list.count, let text = String(bytes: list[i + 46..<i + 46 + name], encoding: .utf8) else { return nil }
            out.append(Entry(name: text, method: Self.number(list, i + 10, 2), flags: Self.number(list, i + 8, 2), size: Self.number(list, i + 24, 4), offset: Self.number(list, i + 42, 4)))
            i = next
        }
        (self.file, entries) = (file, out)
    }

    /// nil for one that's compressed, encrypted or too large.
    func data(_ e: Entry, limit: Int) -> Data? {
        guard e.method == 0, e.flags & 1 == 0, e.size <= limit, let head = file.read(e.offset, 30).map([UInt8].init), Self.number(head, 0, 4) == 0x0403_4B50 else { return nil }
        return file.read(e.offset + 30 + Self.number(head, 26, 2) + Self.number(head, 28, 2), e.size)
    }

    private static func number(_ b: [UInt8], _ at: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } }
}
