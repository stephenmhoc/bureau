import AppKit
import BureauCore
import BureauKit
import Observation
import UniformTypeIdentifiers

/// The images and files in one note's page: what `NoteLayoutManager` draws for them, loaded as they come on screen.
/// Nothing here waits: the space an image takes comes from its record, and the picture arrives when it's ready.
@MainActor
final class NoteFiles {
    enum Picture {
        case loading
        case ready(NSImage, opaque: Bool, pixels: Int)
        case failed(String, at: Date)
    }

    private weak var app: AppModel?
    weak var editor: NoteEditor?
    /// The width there is for an image, and the most height, for a sheet of paper.
    var room: CGFloat = 0
    var tallest = CGFloat.greatestFiniteMagnitude
    /// The selection, drawn over the images in it.
    var selection = NSRange()

    /// What's been read of each attachment. Its record never changes, but it can arrive after the text that shows it.
    private var records: [UUID: Attachment] = [:]
    private var missing: Set<UUID> = []
    private var pictures: [UUID: Picture] = [:]
    /// How large a picture is being loaded, so drawing again meanwhile doesn't load it again.
    private var loading: [UUID: Int] = [:]
    /// Most recently drawn last.
    private var drawn: [UUID] = []
    private static let kept = 16
    /// On paper every image is kept, as large as it was loaded, and says nothing of how it's getting on.
    private(set) var isPrinting = false

    init(app: AppModel?) {
        self.app = app
        watch()
    }

    var store: AttachmentStore? { app?.attachments }

    // MARK: Records and sizes

    func record(_ id: UUID) -> Attachment? {
        if let known = records[id] { return known }
        guard !missing.contains(id) else { return nil }
        let found = store?.attachment(id)
        if let found { records[id] = found } else { missing.insert(id) }
        return found
    }

    func shape(_ id: UUID) -> CGSize {
        let a = record(id), size = NoteImages.size(width: a?.width, height: a?.height, room: max(room, 1))
        guard size.height > tallest else { return size }
        return CGSize(width: max(1, (size.width * tallest / size.height).rounded()), height: tallest)
    }

    /// Sent, waiting, or a record that has come in: all of it is asked for again.
    private func watch() {
        withObservationTracking {
            // Any one attachment's state watches them all.
            _ = store?.state(of: UUID())
            _ = app?.syncStatus
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.changed()
                self?.watch()
            }
        }
    }

    private func changed() {
        let was = missing
        missing = []
        // What couldn't be loaded gets another go now and then, as syncing works again.
        pictures = pictures.filter { if case .failed(_, let at) = $0.value { at > Date(timeIntervalSinceNow: -30) } else { true } }
        let arrived = was.filter { record($0) != nil }
        for id in arrived { pictures[id] = nil }
        if !arrived.isEmpty { editor?.restyleFiles() }
        redraw()
    }

    func redraw() { editor?.page.redrawFiles() }

    // MARK: Pictures

    /// What to draw for an image, which starts loading it, no larger than it's shown.
    func picture(_ id: UUID, size: CGSize, scale: CGFloat) -> Picture {
        if isPrinting { if case .ready? = pictures[id] { return pictures[id]! } else { return .loading } }
        drawn.removeAll { $0 == id }
        drawn.append(id)
        // In steps, so zooming or a wider window doesn't load it again each time.
        let pixels = Int((max(size.width, size.height) * scale / 256).rounded(.up)) * 256
        let now = pictures[id]
        switch now {
        case .ready(_, _, let has)? where has >= pixels: return now!
        case .failed?: return now!
        default: break
        }
        if now == nil { pictures[id] = .loading }
        if loading[id] ?? 0 < pixels {
            loading[id] = pixels
            Task { await load(id, pixels: pixels) }
        }
        // A larger one is on its way; the one there is does until then.
        return now ?? .loading
    }

    private func load(_ id: UUID, pixels: Int) async {
        defer { if loading[id] == pixels { loading[id] = nil } }
        do {
            guard let store else { throw AttachmentStore.Failure.offline }
            guard let image = try await store.thumbnail(for: id, maxPixels: pixels) else { throw AttachmentStore.Failure.notAnImage }
            // The note has been left or scrolled well past, or a larger one came first.
            guard isPrinting || editor?.page.window != nil && drawn.contains(id) else { pictures[id] = nil; return }
            if case .ready(_, _, let has)? = pictures[id], has > pixels { return }
            let opaque = [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
            pictures[id] = .ready(NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)), opaque: opaque, pixels: pixels)
        } catch {
            if case .ready? = pictures[id] { return }
            pictures[id] = .failed(Self.words(error), at: Date())
        }
        // Only what's on screen and a little more stays in memory.
        if !isPrinting, drawn.count > Self.kept {
            let shown = editor?.page.shownFileIDs() ?? [], out = Set(drawn.filter { !shown.contains($0) }.prefix(drawn.count - Self.kept))
            drawn.removeAll(where: out.contains)
            for id in out { pictures[id] = nil }
        }
        redraw()
    }

    /// Everything a note shows, before it's printed. What can't be loaded prints as an empty frame.
    func loadAll(in text: String, scale: CGFloat) async {
        isPrinting = true
        let ids = AttachmentLink.ids(in: text).filter { record($0)?.isImage == true }
        // All of them are in memory at once, so many are a little less sharp.
        let scale = ids.count > 20 ? min(scale, 2) : scale
        for id in ids {
            let size = shape(id)
            await load(id, pixels: Int((max(size.width, size.height) * scale / 256).rounded(.up)) * 256)
        }
    }

    /// The page isn't showing: what it drew can be read again from this Mac.
    func release() {
        pictures = pictures.filter { if case .failed = $0.value { true } else { false } }
        drawn = []
    }

    static func words(_ error: any Error) -> String { (error as? AttachmentStore.Failure)?.description ?? "This couldn’t be opened." }

    // MARK: Getting to the server

    func state(_ id: UUID) -> AttachmentStore.State { isPrinting ? .stored : store?.state(of: id) ?? .stored }

    /// Whether there's something to try again, and what went wrong.
    func problem(_ id: UUID) -> String? {
        if case .failed(let why) = state(id) { return why }
        if case .failed(let why, _)? = pictures[id] { return why }
        return nil
    }

    func retry(_ id: UUID) {
        store?.retry(id)
        if case .failed? = pictures[id] { pictures[id] = nil }
        missing.remove(id)
        redraw()
    }

    // MARK: Files of their own

    /// A name for the file, from its words in the note, that can't lead anywhere but the folder it's saved in.
    static func name(_ words: String, _ a: Attachment?) -> String {
        var name = words.components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        while let first = name.first, first == "." || first.isWhitespace { name.removeFirst() }
        name = String(name.prefix(120))
        if name.isEmpty { name = a?.isImage == true ? "Image" : "File" }
        guard let a, let type = UTType(mimeType: a.mime), type != .data, let ext = type.preferredFilenameExtension else { return name }
        if let has = UTType(filenameExtension: (name as NSString).pathExtension), has.conforms(to: type) || type.conforms(to: has) { return name }
        return name + "." + ext
    }

    /// The decrypted file, where Quick Look can read it. It's the caller's to delete, with its folder.
    func openable(_ id: UUID, words: String) async throws -> URL {
        guard let store else { throw AttachmentStore.Failure.offline }
        let data = try await store.data(for: id), name = Self.name(words, record(id))
        return try await Task.detached(priority: .userInitiated) {
            let folder = try NoteOpened.newFolder()
            let url = folder.appending(path: name)
            do { try data.write(to: url) } catch { try? FileManager.default.removeItem(at: folder); throw error }
            return url
        }.value
    }
}

/// Decrypted copies for Quick Look, and files another app is making for a note, which only I can read. Each goes as soon as it's
/// done with, and whatever is left when Bureau starts and quits and when it's disconnected.
nonisolated enum NoteOpened {
    static let folder = FileManager.default.temporaryDirectory.appending(path: "Opened", directoryHint: .isDirectory)
    static func newFolder() throws -> URL {
        let new = folder.appending(path: UUID().uuidString, directoryHint: .isDirectory), mine: [FileAttributeKey: Any] = [.posixPermissions: 0o700]
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: mine)
        // One left by an earlier version could be read by others.
        try FileManager.default.setAttributes(mine, ofItemAtPath: folder.path)
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false, attributes: mine)
        return new
    }

    static func clear() { try? FileManager.default.removeItem(at: folder) }
}

nonisolated enum NoteFileProblem: Error { case folder }

/// Something on its way into a note: chosen, pasted or dropped.
enum NoteFileItem: Sendable {
    case file(URL)
    case image(Data)

    private static let images: [NSPasteboard.PasteboardType] = [.png, .init(UTType.jpeg.identifier), .init(UTType.heic.identifier), .init(UTType.gif.identifier), .init(UTType.webP.identifier), .tiff]
    static let types: [NSPasteboard.PasteboardType] = [.fileURL] + images

    /// Files, or a picture. Text wins over a picture of itself, which spreadsheets and the like copy too, but a picture
    /// copied from a web page comes with only its address.
    static func items(in pasteboard: NSPasteboard) -> [NoteFileItem] {
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty { return urls.map(NoteFileItem.file) }
        if let text = pasteboard.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty, !NoteLinks.isAddress(text) { return [] }
        return images.lazy.compactMap { pasteboard.data(forType: $0) }.first.map { [.image($0)] } ?? []
    }

    /// Puts it in the store. Images are taken as images whenever they can be read as one.
    func add(to store: AttachmentStore, note: UUID) async throws -> (markdown: String, isImage: Bool) {
        switch self {
        case .image(let data): return (try await store.addImage(data, to: note).markdown, true)
        case .file(let url):
            let read = try await Task.detached(priority: .userInitiated) {
                let open = url.startAccessingSecurityScopedResource()
                defer { if open { url.stopAccessingSecurityScopedResource() } }
                let type = UTType(filenameExtension: url.pathExtension) ?? .data, about = try url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
                if about.isDirectory == true { throw NoteFileProblem.folder }
                // Known before it's read: a large photo is made smaller, but nothing else is.
                if about.fileSize ?? 0 > (type.conforms(to: .image) ? 400_000_000 : Blob.maxPlainBytes) { throw AttachmentStore.Failure.tooLarge }
                return (try Data(contentsOf: url), type)
            }.value
            if read.1.conforms(to: .image) {
                do { return (try await store.addImage(read.0, to: note).markdown, true) } catch AttachmentStore.Failure.notAnImage {}
            }
            let mime = read.1.preferredMIMEType.flatMap { $0.hasPrefix("image/") ? nil : $0 } ?? "application/octet-stream"
            return (try await store.addFile(read.0, name: url.lastPathComponent, mime: mime, to: note).markdown, false)
        }
    }
}
