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
///
/// What that job does, which decides what can be relied on here:
/// - `raw/` has each notebook's own file under its bare name, so namesakes in different folders overwrite each other's. The
///   list's `sha256` of a notebook is of what's in its file, member by member, and tells whose file it is. `page_records` are
///   made from whichever file is there, so for the other notebook they're wrong.
/// - `pages/<id>/` is always the notebook's own. All of it is replaced when the notebook changes, transcripts included, while
///   `transcripts.json` still lists those. So a transcript that's there is of the picture beside it, and one that isn't says nothing.
/// - The pictures are numbered by the notebook's `pages`, where it has that, and else by the names of the pages' files, which is
///   how `page_records` always are.
struct RemarkableFolder {
    static let maxJSON = 4 << 20, maxNotebook = 500 << 20, maxPicture = 24 << 20, maxTranscript = 256 << 10
    static let maxPages = 20_000
    /// The guides every tablet comes with.
    static let guides: Set<String> = ["Go further", "Learn the basics"]

    enum Trouble: Error { case missing, busy, unreadable }

    /// Why something isn't brought in, or not all of it, for the log and `remarkable-check`.
    enum Reason: String, Sendable, CaseIterable {
        case badEntry = "notebooks the list has no sense of", trash = "notebooks in the tablet's trash", skipped = "notebooks left out by the settings"
        case guide = "guides that came with the tablet", empty = "notebooks with nothing written in them", undrawn = "notebooks the job couldn't draw"
        case noPicture = "pages whose picture is missing or broken", waiting = "notebooks waiting for a missing or broken picture"
        case late = "pages waiting for the job's next good run"
        case blank = "blank pages", torn = "pages torn out"
        /// Those come in, without their text for now.
        case unread = "pages not read yet", lostText = "pages whose text was read but isn't in the folder", fresh = "pages whose text is just being written"
        case oldText = "pages whose text is of an earlier version"

        /// Something's wrong, rather than being as it should.
        var isTrouble: Bool { [.badEntry, .undrawn, .noPicture, .waiting, .late].contains(self) }
    }

    struct Page: Sendable {
        var hash: String, written: String?, picture: [String]
        /// nil when there's none of the picture as it is.
        var transcript: [String]?
        var isBlank: Bool
    }

    struct Found: Sendable { var book: ScanBook, pages: [Page], firstSeen: String }

    /// What was found, all of it from one moment between two runs of the other job.
    struct Reading: Sendable {
        var found: [Found] = [], left: [Reason: Int] = [:]
        let moment: Moment
    }

    /// The other job writes the first of these before and after everything else, and the second near the end.
    struct Moment: Sendable, Equatable { let run: Data, list: FileMark, isCutOff: Bool }

    /// What a notebook's own file says.
    struct Notebook: Sendable {
        var id: UUID, name: String?
        /// In the order of the pictures, and as `page_records` has them.
        var pages: [UUID], sorted: [UUID]
        var places: [UUID: Int], count: Int
    }

    /// What was worked out before, and needn't be again while the files stay the same.
    struct Memory: Sendable {
        /// Without a digest, or a hash, when the file was no such thing.
        var raw: [String: (mark: FileMark, digest: String?, notebook: Notebook?)] = [:]
        var pictures: [String: (mark: FileMark, hash: String?, ink: ScanInk?)] = [:]
    }

    let source: RemarkableSource
    private let root: SafeFolder

    init(_ source: RemarkableSource) throws {
        self.source = source
        guard let root = SafeFolder(source.directory) else { throw Trouble.missing }
        self.root = root
    }

    func moment() throws -> Moment {
        guard let run = root.file(["last-run.json"])?.whole(limit: 1 << 20), let status = try? JSONDecoder().decode(LastRun.self, from: run).status else { throw Trouble.unreadable }
        guard ["ok", "partial", "error"].contains(status) else { throw Trouble.busy }
        guard let list = root.file(["manifest.json"])?.mark else { throw Trouble.unreadable }
        return Moment(run: run, list: list, isCutOff: status == "error")
    }

    /// Since when the other job has been at work, if it is.
    func busySince() -> Date? {
        guard case .some(let file) = root.file(["last-run.json"]), (try? moment()) == nil, file.whole(limit: 1 << 20).flatMap({ try? JSONDecoder().decode(LastRun.self, from: $0) })?.status == "running" else { return nil }
        return Date(timeIntervalSince1970: Double(file.mark.modified) / 1e9)
    }

    func read(_ memory: inout Memory, now: Date = Date()) throws -> Reading {
        let moment = try moment()
        guard let list = root.file(["manifest.json"])?.whole(limit: Self.maxJSON), let documents = try? JSONDecoder().decode(Manifest.self, from: list).documents else { throw Trouble.unreadable }
        var transcripts: [String: Lossy<Transcript>] = [:]
        // There's none until something has been read.
        if let file = root.file(["transcripts.json"]) {
            guard let data = file.whole(limit: Self.maxJSON), let read = try? JSONDecoder().decode([String: Lossy<Transcript>].self, from: data) else { throw Trouble.unreadable }
            transcripts = read
        }

        var out = Reading(moment: moment), seen: Set<UUID> = [], still = Memory(), total = 0
        func leave(_ why: Reason, _ n: Int = 1) { if n > 0 { out.left[why, default: 0] += n } }
        for d in documents.map(\.value) {
            guard let d, case let path = RemarkableSource.parts(d.path), let last = path.last, path.count <= 50, SafeFolder.isName(d.id), SafeFolder.isName(d.file), Blob.isValidID(d.sha256) else { leave(.badEntry); continue }
            if path[0] == "trash" { leave(.trash); continue }
            if Self.guides.contains(d.id) || transcripts["\(d.id)#1"]?.value?.status == "skipped-stock" { leave(.guide); continue }
            if source.skips(path) { leave(.skipped); continue }
            if d.failed { leave(.undrawn); continue }
            let count = d.pages ?? 0
            guard d.strokes != 0, count > 0 else { leave(.empty); continue }
            guard count <= Self.maxPages - total else { leave(.waiting); continue }
            total += count

            var own = notebook(d, &memory, &still)
            // Then it isn't what was drawn.
            if own?.pages.count != count { own = nil }
            if let id = own?.id, !seen.insert(id).inserted { leave(.badEntry); continue }
            let records = Dictionary(d.page_records.compactMap(\.value).map { ($0.page, $0) }, uniquingKeysWith: { a, _ in a }), changed = d.updated_at.map { String($0.prefix(10)) }.flatMap { Schema.isDay($0) ? $0 : nil }
            var pages: [Page] = [], inks: [ScanInk?] = [], ids: [UUID] = [], missing = 0, unseen: Set<UUID> = []
            for n in 1...count {
                let file = "page-\(n < 10 ? "0" : "")\(n)", picture = ["pages", d.id, file + ".png"]
                guard let (mark, hash, ink) = look(picture, &memory, &still) else { missing += 1; own.map { _ = unseen.insert($0.pages[n - 1]) }; continue }
                var page = Page(hash: hash, written: changed, picture: picture, isBlank: ink?.isBlank ?? false || records[n]?.strokes == 0)
                if let own {
                    ids.append(own.pages[n - 1])
                    // The day this page changed, though never after its notebook did: the job starts anew when a file has been another's.
                    let day = own.sorted.firstIndex(of: own.pages[n - 1]).flatMap { records[$0 + 1]?.content_date }.flatMap { Schema.isDay($0) ? $0 : nil }
                    page.written = [day, changed].compactMap { $0 }.min()
                }
                if !page.isBlank, own.map({ $0.places[$0.pages[n - 1]] != nil }) ?? true {
                    let text = ["pages", d.id, file + ".md"], t = transcripts["\(d.id)#\(n)"]?.value
                    if let t, t.status == "transcribed", t.doc == d.id, t.page == n {
                        if let it = root.file(text)?.mark {
                            if isFresh(it, now) { leave(.fresh) }
                            else if it.modified < mark.modified || (own != nil && t.transcribed_sha != records[n]?.sha256) { leave(.oldText) }
                            else { page.transcript = text }
                        } else { leave(.lostText) }
                    } else { leave(.unread) }
                }
                pages.append(page)
                inks.append(ink)
            }
            if own == nil, missing > 0 {
                // Without ids, it takes all of them to tell which is which.
                leave(.waiting)
                continue
            }
            leave(.noPicture, missing)
            leave(.blank, pages.count { $0.isBlank })
            let (name, folder) = Self.name(own?.name, path, last)
            out.found.append(Found(book: ScanBook(job: d.id, path: d.path, digest: d.sha256, name: name, folder: folder, pages: zip(pages, inks).map { .init(hash: $0.hash, ink: $1, isBlank: $0.isBlank) },
                                                  own: own.map { .init(document: $0.id, pages: ids, places: $0.places, count: $0.count, missing: unseen) }),
                                   pages: pages, firstSeen: String(d.first_seen?.prefix(10) ?? "")))
        }
        memory = still
        guard try self.moment() == moment else { throw Trouble.busy }
        return out
    }

    /// The notebook's true name, which may have slashes in it that made folders of its path, and the folders it's really in.
    static func name(_ own: String?, _ path: [String], _ last: String) -> (String, [String]) {
        let own = own.map(tidy).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
        let parts = own.map(RemarkableSource.parts) ?? []
        return (own ?? tidy(last), path.dropLast(!parts.isEmpty && path.suffix(parts.count) == parts[...] ? parts.count : 1).map(tidy))
    }

    /// What a page says, unless it's being written.
    func transcript(_ path: [String], now: Date = Date()) -> String? {
        guard let file = root.file(path), !isFresh(file.mark, now), let data = file.whole(limit: Self.maxTranscript), let text = String(data: data, encoding: .utf8) else { return nil }
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").filter { $0 != "\0" && $0 != "\u{FEFF}" }
        // The job never writes an empty one.
        return clean.allSatisfy(\.isWhitespace) ? nil : clean
    }

    func picture(_ path: [String], hash: String) -> (data: Data, width: Int, height: Int)? {
        guard let data = root.file(path)?.whole(limit: Self.maxPicture), Blob.hex(SHA256.hash(data: data)) == hash, let size = PagePicture.size(data) else { return nil }
        return (data, size.width, size.height)
    }

    private func look(_ path: [String], _ memory: inout Memory, _ still: inout Memory) -> (mark: FileMark, hash: String, ink: ScanInk?)? {
        let key = path.joined(separator: "/")
        guard let file = root.file(path) else { return nil }
        var known = memory.pictures[key]
        if known?.mark != file.mark {
            let data = file.whole(limit: Self.maxPicture)
            // One that can't be read now may be the next time, unlike one that isn't a picture.
            guard file.isUnchanged, !file.hasFailed else { return nil }
            known = data.flatMap { d in PagePicture.size(d).map { _ in (file.mark, Blob.hex(SHA256.hash(data: d)), PagePicture.ink(d)) } } ?? (file.mark, nil, nil)
        }
        still.pictures[key] = known
        return known.flatMap { k in k.hash.map { (k.mark, $0, k.ink) } }
    }

    /// Either way: the other job's clock may be a little ahead.
    private func isFresh(_ mark: FileMark, _ now: Date) -> Bool { abs(now.timeIntervalSince1970 - Double(mark.modified) / 1e9) < source.settling }

    /// On one line, and not absurdly long.
    private static func tidy(_ name: String) -> String {
        String(String.UnicodeScalarView(name.unicodeScalars.map { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) ? " " : $0 }).prefix(255))
    }

    // MARK: Notebooks

    /// What the notebook's own file says, or nil when the one there is another's or can't be read.
    private func notebook(_ d: Manifest.Document, _ memory: inout Memory, _ still: inout Memory) -> Notebook? {
        guard let file = root.file(["raw", d.file]), file.mark.size <= Self.maxNotebook else { return nil }
        var known = still.raw[d.file] ?? memory.raw[d.file]
        if known?.mark != file.mark {
            let zip = NotebookZip(file), digest = zip?.digest(), notebook = digest == nil ? nil : zip.flatMap(Self.notebook)
            guard file.isUnchanged, !file.hasFailed else { return nil }
            known = (file.mark, digest, notebook)
        }
        still.raw[d.file] = known
        return known?.digest == d.sha256 ? known?.notebook : nil
    }

    static func notebook(_ zip: NotebookZip) -> Notebook? {
        let names = zip.entries.map(\.name).filter { $0.hasSuffix(".rm") }.sorted { $0.utf8.lexicographicallyPrecedes($1.utf8) }
        let ids = names.compactMap { name -> (UUID, UUID)? in
            let parts = name.dropLast(3).split(separator: "/", omittingEmptySubsequences: false)
            guard parts.count == 2, let d = UUID(uuidString: String(parts[0])), let p = UUID(uuidString: String(parts[1])) else { return nil }
            return (d, p)
        }
        // Any that isn't a page would shift the numbers of the rest.
        guard let id = ids.first?.0, ids.count == names.count, ids.allSatisfy({ $0.0 == id }), Set(ids.map(\.1)).count == ids.count else { return nil }
        func member(_ end: String) -> NotebookZip.Entry? { zip.entries.first { $0.name.hasSuffix(end) && UUID(uuidString: String($0.name.dropLast(end.count))) == id } }
        let sorted = ids.map(\.1), name = member(".metadata").flatMap { zip.data($0, limit: maxJSON) }.flatMap { try? JSONDecoder().decode(Metadata.self, from: $0) }?.visibleName
        guard zip.entries.count(where: { $0.name.hasSuffix(".content") && !$0.name.contains("/") }) <= 1 else { return nil }
        var out = Notebook(id: id, name: name, pages: sorted, sorted: sorted, places: Dictionary(uniqueKeysWithValues: sorted.enumerated().map { ($1, $0 + 1) }), count: sorted.count)
        guard let list = member(".content") else { return out }
        // Without its order, what's remembered of the notebook is better.
        guard let content = zip.data(list, limit: maxJSON).flatMap({ try? JSONDecoder().decode(Content.self, from: $0) }) else { return nil }
        let drawn = content.listed.filter(Set(sorted).contains)
        if !drawn.isEmpty { out.pages = drawn }
        guard Set(out.pages).count == out.pages.count else { return nil }
        // Its own list, unless that's of other pages altogether. One that has them only as deleted is right: they're torn out.
        if !content.all.isDisjoint(with: sorted) { (out.places, out.count) = (Dictionary(content.order.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { a, _ in a }), content.order.count) }
        return out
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

        struct Page: Decodable, Sendable { let page: Int, sha256: String, content_date: String?, strokes: Double?
            enum CodingKeys: CodingKey { case page, sha256, content_date, strokes }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                (page, sha256) = (try c.decode(Int.self, forKey: .page), try c.decode(String.self, forKey: .sha256))
                (content_date, strokes) = (try? c.decode(String.self, forKey: .content_date), try? c.decode(Double.self, forKey: .strokes))
            }
        }

        struct Document: Decodable, Sendable {
            let id: String, file: String, sha256: String, path: String, first_seen: String?, updated_at: String?, pages: Int?, strokes: Double?, failed: Bool, page_records: [Lossy<Page>]
            enum CodingKeys: CodingKey { case id, file, sha256, path, first_seen, updated_at, pages, strokes, render_error, page_records }
            init(from decoder: any Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                (id, file) = (try c.decode(String.self, forKey: .id), try c.decode(String.self, forKey: .file))
                (sha256, path) = (try c.decode(String.self, forKey: .sha256), try c.decode(String.self, forKey: .path))
                (first_seen, updated_at) = (try? c.decode(String.self, forKey: .first_seen), try? c.decode(String.self, forKey: .updated_at))
                (pages, strokes) = (try? c.decode(Int.self, forKey: .pages), try? c.decode(Double.self, forKey: .strokes))
                failed = c.contains(.render_error) && (try? c.decodeNil(forKey: .render_error)) != true && (try? c.decode(Bool.self, forKey: .render_error)) != false
                page_records = (try? c.decode([Lossy<Page>].self, forKey: .page_records)) ?? []
            }
        }
    }

    struct Transcript: Decodable, Sendable {
        let doc: String, page: Int, status: String, transcribed_sha: String?
    }

    private struct Metadata: Decodable { let visibleName: String }

    /// The notebook's own list of its pages.
    private struct Content: Decodable {
        let order: [UUID], all: Set<UUID>
        /// What the pictures go by, where there's any.
        let listed: [UUID]
        private enum CodingKeys: CodingKey { case cPages, pages, pageList }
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
            func list(_ key: CodingKeys) -> [UUID] { ((try? c.decode([Lossy<String>].self, forKey: key)) ?? []).compactMap(\.value).compactMap(UUID.init(uuidString:)) }
            listed = list(.pages).isEmpty ? list(.pageList) : list(.pages)
            if let new = try? c.decode(Pages.self, forKey: .cPages) {
                let pages = new.pages.compactMap(\.value)
                order = pages.filter { !$0.isDeleted }.compactMap { UUID(uuidString: $0.id) }
                all = Set(pages.compactMap { UUID(uuidString: $0.id) })
            } else {
                order = listed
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
    /// Whether the disk didn't give what the file has.
    private(set) var hasFailed = false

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
            guard n > 0 else { hasFailed = true; return nil }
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

/// The members of a zip, which is what the tablet's notebooks are.
struct NotebookZip {
    struct Entry { let name: String, method: Int, flags: Int, packed: Int, size: Int, offset: Int }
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
            out.append(Entry(name: text, method: Self.number(list, i + 10, 2), flags: Self.number(list, i + 8, 2), packed: Self.number(list, i + 20, 4), size: Self.number(list, i + 24, 4), offset: Self.number(list, i + 42, 4)))
            i = next
        }
        (self.file, entries) = (file, out)
    }

    /// The bytes of one, a piece at a time. False if it's encrypted or broken.
    private func read(_ e: Entry, _ sink: (ArraySlice<UInt8>) -> Bool) -> Bool {
        guard e.flags & 1 == 0, let head = file.read(e.offset, 30).map([UInt8].init), Self.number(head, 0, 4) == 0x0403_4B50 else { return false }
        var at = e.offset + 30 + Self.number(head, 26, 2) + Self.number(head, 28, 2), size = 0
        switch e.method {
        case 0:
            let end = at + e.size
            guard e.packed == e.size else { return false }
            while at < end {
                guard let piece = file.read(at, min(1 << 20, end - at)).map([UInt8].init), sink(piece[...]) else { return false }
                at += piece.count
            }
            return true
        case 8:
            guard e.packed <= 32 << 20, let packed = file.read(at, e.packed) else { return false }
            return Inflate.run([UInt8](packed), limit: e.size) { size += $0.count; return sink($0) } && size == e.size
        default: return false
        }
    }

    /// nil for one that's too large, or that can't be read.
    func data(_ e: Entry, limit: Int) -> Data? {
        guard e.size <= limit else { return nil }
        var out = Data()
        return read(e) { out.append(contentsOf: $0); return true } ? out : nil
    }

    /// What the job calls a notebook's `sha256`: of the names of its members, in order, each with the hash of what's in it.
    func digest() -> String? {
        var hash = SHA256(), total = 0
        for e in entries.sorted(by: { $0.name.utf8.lexicographicallyPrecedes($1.name.utf8) }) where !e.name.hasSuffix("/") {
            total += e.size
            var member = SHA256()
            guard total <= RemarkableFolder.maxNotebook * 2, read(e, { member.update(data: $0); return true }) else { return nil }
            hash.update(data: Data(e.name.utf8))
            hash.update(data: Data(member.finalize()))
        }
        return Blob.hex(hash.finalize())
    }

    private static func number(_ b: [UInt8], _ at: Int, _ bytes: Int) -> Int { (0..<bytes).reduce(0) { $0 | Int(b[at + $1]) << (8 * $1) } }
}
