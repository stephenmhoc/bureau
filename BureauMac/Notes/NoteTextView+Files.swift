import AppKit
import BureauCore
import BureauKit
import BureauPublish
import Quartz
import UniformTypeIdentifiers

nonisolated extension NSPasteboard.PasteboardType {
    /// The Markdown of an image dragged out of a note, so another note can take it as it is.
    static let noteImage = NSPasteboard.PasteboardType("com.merimerimeri.bureau.note-image")
}

/// An image or a file under the pointer or in the selection.
struct NoteFileSpot {
    var id: UUID
    /// The image's description or the file's name.
    var words: String
    var isImage: Bool
    /// The image's whole line, without its ending, or the file's name.
    var range: NSRange
    /// In the view.
    var rect: NSRect
}

/// Images and files in the page: selecting, opening, dragging, copying, and taking in new ones.
extension NoteTextView {
    // MARK: Where they are

    private func place(_ rect: NSRect) -> NSRect { rect.offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y) }

    func fileSpot(at point: NSPoint) -> NoteFileSpot? {
        guard let textContainer, let storage = textStorage, storage.length > 0 else { return nil }
        let p = NSPoint(x: point.x - textContainerOrigin.x, y: point.y - textContainerOrigin.y)
        let i = marks.characterIndexForGlyph(at: marks.glyphIndex(for: p, in: textContainer))
        guard i < storage.length else { return nil }
        let line = (string as NSString).lineRange(for: NSRange(location: i, length: 0))
        if let spot = image(on: line) { return spot.rect.contains(point) ? spot : nil }
        var found: NoteFileSpot?
        storage.enumerateAttribute(.noteFile, in: line) { value, range, stop in
            guard let id = value as? UUID, let rect = marks.chips(range).first(where: { $0.contains(p) }) else { return }
            found = NoteFileSpot(id: id, words: (string as NSString).substring(with: range), isImage: false, range: range, rect: place(rect))
            stop.pointee = true
        }
        return found
    }

    /// The image a line is.
    func image(on line: NSRange) -> NoteFileSpot? {
        guard let storage = textStorage, line.location < storage.length else { return nil }
        var range = NSRange()
        guard let image = storage.attribute(.noteImage, at: line.location, longestEffectiveRange: &range, in: NSRange(location: 0, length: storage.length)) as? NoteImage,
              let rect = marks.imageRect(at: range.location) else { return nil }
        return NoteFileSpot(id: image.id, words: image.alt, isImage: true, range: range, rect: place(rect))
    }

    /// The image that's selected, by a click or from the text around it.
    var selectedImage: NoteFileSpot? {
        let selected = selectedRange()
        guard selected.length > 0 else { return nil }
        return image(on: NSRange(location: selected.location, length: 0)).flatMap { $0.range == selected ? $0 : nil }
    }

    private var shownCharacters: NSRange {
        guard let textContainer, let storage = textStorage, storage.length > 0 else { return NSRange() }
        let glyphs = marks.glyphRange(forBoundingRectWithoutAdditionalLayout: visibleRect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y), in: textContainer)
        let shown = marks.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        return NSIntersectionRange(shown, NSRange(location: 0, length: storage.length))
    }

    /// The images and files on screen.
    private func shownFiles() -> [NoteFileSpot] {
        var out: [NoteFileSpot] = []
        let shown = shownCharacters
        guard window != nil, shown.length > 0, let storage = textStorage else { return [] }
        storage.enumerateAttribute(.noteImage, in: shown) { value, range, _ in
            if value != nil, let spot = image(on: range) { out.append(spot) }
        }
        storage.enumerateAttribute(.noteFile, in: shown) { value, range, _ in
            guard let id = value as? UUID else { return }
            for rect in marks.chips(range) { out.append(NoteFileSpot(id: id, words: (string as NSString).substring(with: range), isImage: false, range: range, rect: place(rect))) }
        }
        return out
    }

    func redrawFiles() { for spot in shownFiles() { setNeedsDisplay(spot.rect.insetBy(dx: -5, dy: -5)) } }

    func shownFileIDs() -> Set<UUID> { Set(shownFiles().map(\.id)) }

    /// Where an image or file is now. The text can change while a menu is open or something is dragged.
    func spot(of id: UUID, near location: Int? = nil) -> NoteFileSpot? {
        guard let storage = textStorage else { return nil }
        var found: [NoteFileSpot] = []
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.noteImage, in: whole) { value, range, _ in
            if let image = value as? NoteImage, image.id == id { found.append(NoteFileSpot(id: id, words: image.alt, isImage: true, range: range, rect: .zero)) }
        }
        storage.enumerateAttribute(.noteFile, in: whole) { value, range, _ in
            if value as? UUID == id { found.append(NoteFileSpot(id: id, words: (string as NSString).substring(with: range), isImage: false, range: range, rect: .zero)) }
        }
        return found.min { abs($0.range.location - (location ?? 0)) < abs($1.range.location - (location ?? 0)) }
    }

    /// All of a file's Markdown, around the words that are shown.
    func linkRange(_ spot: NoteFileSpot) -> NSRange {
        let s = string as NSString, from = spot.range.location - (spot.range.location > 1 && s.character(at: spot.range.location - 2) == 33 ? 2 : 1)
        let end = s.range(of: ")", range: NSRange(location: NSMaxRange(spot.range), length: s.length - NSMaxRange(spot.range)))
        return NSRange(location: from, length: (end.location == NSNotFound ? NSMaxRange(spot.range) : NSMaxRange(end)) - from)
    }

    /// VoiceOver can't see what's only drawn.
    func fileElements() -> [Any] {
        shownFiles().map { spot in
            let e = NoteFileElement(spot, in: self)
            e.setAccessibilityParent(self)
            e.setAccessibilityRole(spot.isImage ? .image : .button)
            e.setAccessibilityLabel(spot.words.isEmpty ? "Image" : spot.words)
            if let problem = editor?.files.problem(spot.id) { e.setAccessibilityHelp(problem) } else if editor?.files.state(spot.id) != .stored { e.setAccessibilityHelp("Not uploaded yet") }
            if let window { e.setAccessibilityFrame(window.convertToScreen(convert(spot.rect, to: nil))) }
            return e
        }
    }

    /// The checkboxes on screen, which are only drawn too.
    func boxElements() -> [Any] {
        guard let window, let storage = textStorage, shownCharacters.length > 0 else { return [] }
        let s = string as NSString
        var out: [Any] = []
        storage.enumerateAttribute(.noteMark, in: s.lineRange(for: shownCharacters)) { value, range, _ in
            guard case .check(let done)? = value as? NoteMark, let rect = marks.checkbox(at: range.location) else { return }
            var contents = 0
            s.getLineStart(nil, end: nil, contentsEnd: &contents, for: range)
            let e = NoteBoxElement(at: range.location, in: self)
            e.setAccessibilityParent(self)
            e.setAccessibilityRole(.checkBox)
            e.setAccessibilityLabel(Note.plainText(s.substring(with: NSRange(location: NSMaxRange(range), length: max(0, contents - NSMaxRange(range))))) ?? "Empty Item")
            e.setAccessibilityValue(done ? 1 : 0)
            e.setAccessibilityEnabled(isEditable)
            e.setAccessibilityFrame(window.convertToScreen(convert(place(rect), to: nil)))
            out.append(e)
        }
        return out
    }

    func pressFile(_ spot: NoteFileSpot) {
        if editor?.files.problem(spot.id) != nil { editor?.files.retry(spot.id) } else { quickLook(spot) }
    }

    // MARK: The mouse

    /// Returns true when the click was on an image or a file.
    func clickFile(_ event: NSEvent, at point: NSPoint) -> Bool {
        guard let editor, let spot = fileSpot(at: point), !event.modifierFlags.contains(.shift) else { return false }
        // While its Markdown shows, the words under the image are text like any other; the image itself never is.
        if editor.files.problem(spot.id) != nil, event.clickCount == 1, !spot.isImage || marks.retryRect(spot.id, in: spot.rect).contains(point) {
            editor.files.retry(spot.id)
            return true
        }
        window?.makeFirstResponder(self)
        // The first of the two clicks opened it.
        if !spot.isImage, event.clickCount > 1 { return true }
        if spot.isImage {
            setSelectedRange(spot.range)
            if event.clickCount == 2 { quickLook(spot); return true }
        }
        guard let first = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) else { return true }
        var next = first
        while next.type == .leftMouseDragged {
            let to = convert(next.locationInWindow, from: nil)
            if hypot(to.x - point.x, to.y - point.y) > 4 { drag(spot, event); return true }
            guard let e = window?.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) else { return true }
            next = e
        }
        if !spot.isImage { quickLook(spot) }
        return true
    }

    private func drag(_ spot: NoteFileSpot, _ event: NSEvent) {
        guard let editor, let now = self.spot(of: spot.id, near: spot.range.location) else { return }
        let promise = NoteFilePromise.make(spot, files: editor.files, markdown: (string as NSString).substring(with: now.isImage ? now.range : linkRange(now)))
        let item = NSDraggingItem(pasteboardWriter: promise), image = marks.dragImage(spot.id)
        var frame = spot.rect
        // Small enough to see where it's going.
        let scale = min(1, 220 / max(frame.width, frame.height))
        frame.size = NSSize(width: frame.width * scale, height: frame.height * scale)
        let at = convert(event.locationInWindow, from: nil)
        frame.origin = NSPoint(x: at.x - frame.width / 2, y: at.y - frame.height / 2)
        item.setDraggingFrame(frame, contents: image ?? NSWorkspace.shared.icon(for: .data))
        beginDraggingSession(with: [item], event: event, source: self)
    }

    // MARK: Quick Look, saving and copying

    func quickLook(_ spot: NoteFileSpot) {
        guard let editor else { return }
        let look = NoteQuickLook.shared
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible, look.id == spot.id { return QLPreviewPanel.shared().orderOut(nil) }
        look.asked += 1
        let mine = look.asked
        Task {
            do {
                let url = try await editor.files.openable(spot.id, words: spot.words)
                // Gone to another note, or something else was asked for meanwhile.
                guard window != nil, look.asked == mine else {
                    try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
                    return
                }
                look.show(url, id: spot.id, from: window.map { $0.convertToScreen(convert(spot.rect, to: nil)) })
                guard let panel = QLPreviewPanel.shared() else { return }
                // The panel asks from the first responder up, which may be the sidebar.
                window?.makeFirstResponder(self)
                panel.updateController()
                guard panel.dataSource === look else { return look.forget() }
                panel.reloadData()
                if !panel.isVisible { panel.makeKeyAndOrderFront(nil) }
            } catch { editor.problem = NoteFiles.words(error) }
        }
    }

    // Quick Look only ever asks on the main thread; its older declarations don't say so.
    nonisolated override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool { MainActor.assumeIsolated { NoteQuickLook.shared.url != nil } }
    nonisolated override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { NoteQuickLook.shared.control(true) } }
    nonisolated override func endPreviewPanelControl(_ panel: QLPreviewPanel!) { MainActor.assumeIsolated { NoteQuickLook.shared.control(false) } }

    func save(_ spot: NoteFileSpot) {
        guard let editor, let window else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = NoteExport.fileName(spot.words, for: editor.files.record(spot.id))
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task {
                do {
                    guard let store = editor.files.store else { throw AttachmentStore.Failure.offline }
                    let data = try await store.data(for: spot.id)
                    try await Task.detached { try data.write(to: url) }.value
                } catch { editor.problem = NoteFiles.words(error) }
            }
        }
    }

    /// The picture for other apps, and its Markdown for notes.
    func copyFile(_ spot: NoteFileSpot, to pasteboard: NSPasteboard = .general) {
        let markdown = AttachmentLink.markdown(spot.id, alt: spot.words, isImage: spot.isImage)
        pasteboard.setMarkdown(markdown)
        let mine = pasteboard.changeCount
        guard spot.isImage, let files = editor?.files, let type = files.record(spot.id).flatMap({ UTType(mimeType: $0.mime) }) else { return }
        Task {
            // Unless something else has been copied while it loaded.
            guard let data = try? await files.store?.data(for: spot.id), pasteboard.changeCount == mine else { return }
            pasteboard.setMarkdown(markdown)
            pasteboard.setData(data, forType: .init(type.identifier))
        }
    }

    /// The items at the top of the menu for an image or a file.
    func fileMenu(at point: NSPoint) -> [NSMenuItem] {
        guard let spot = fileSpot(at: point), let editor else { return [] }
        if spot.isImage { setSelectedRange(spot.range) }
        func item(_ title: String, _ action: Selector) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: "")
            i.target = self
            i.representedObject = spot
            return i
        }
        var out: [NSMenuItem] = []
        if let problem = editor.files.problem(spot.id) {
            out += [NSMenuItem(title: problem, action: nil, keyEquivalent: ""), item("Try Again", #selector(retryFile(_:))), .separator()]
        }
        let what = spot.isImage ? "Image" : "File"
        out += [item("Quick Look", #selector(lookAtFile(_:))), item("Save \(what)…", #selector(saveFile(_:))), item("Copy \(what)", #selector(copyFileItem(_:)))]
        if isEditable, spot.isImage { out += [item("Describe Image", #selector(describeFile(_:))), item("Delete Image", #selector(deleteFile(_:)))] }
        return out
    }

    @objc private func retryFile(_ item: NSMenuItem) { (item.representedObject as? NoteFileSpot).map { editor?.files.retry($0.id) } }
    @objc private func lookAtFile(_ item: NSMenuItem) { (item.representedObject as? NoteFileSpot).map(quickLook) }
    @objc private func saveFile(_ item: NSMenuItem) { (item.representedObject as? NoteFileSpot).map(save) }
    @objc private func copyFileItem(_ item: NSMenuItem) { (item.representedObject as? NoteFileSpot).map { copyFile($0) } }
    @objc private func deleteFile(_ item: NSMenuItem) { editor?.deleteSelectedImage() }
    /// The words between the brackets, ready to be typed: what VoiceOver says and what shows where the image can't.
    @objc private func describeFile(_ item: NSMenuItem) {
        guard let old = item.representedObject as? NoteFileSpot, let spot = spot(of: old.id, near: old.range.location) else { return }
        window?.makeFirstResponder(self)
        let bracket = (string as NSString).range(of: "[", range: spot.range)
        guard bracket.location != NSNotFound else { return }
        setSelectedRange(NSRange(location: bracket.location + 1, length: spot.words.utf16.count))
    }

    // MARK: Taking in

    /// Pastes an image, files, or text that has images of other notes in it. False when it's only text.
    func pasteFiles(from pasteboard: NSPasteboard) -> Bool {
        guard isEditable, !hasMarkedText(), let editor else { return false }
        if let text = pasteboard.words, text.range(of: AttachmentLink.prefix, options: .caseInsensitive) != nil {
            editor.insert(text: text, at: selectedRange())
            return true
        }
        let items = NoteFileItem.items(in: pasteboard)
        guard !items.isEmpty else { return false }
        editor.add(items, at: selectedRange())
        return true
    }

    private static let promises = NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// Images from the iPhone's camera come in this way too.
    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] { isEditable ? super.readablePasteboardTypes + [.init(NoteCopy.raw)] + NoteFileItem.types : super.readablePasteboardTypes }
    override var acceptableDragTypes: [NSPasteboard.PasteboardType] {
        isEditable ? [.noteImage] + NoteFileItem.types + Self.promises + super.acceptableDragTypes + [.init(NoteCopy.raw)] : super.acceptableDragTypes
    }

    override func readSelection(from pasteboard: NSPasteboard, type: NSPasteboard.PasteboardType) -> Bool {
        if NoteFileItem.types.contains(type) {
            if pasteFiles(from: pasteboard) { return true }
            // A picture of the text that comes with it, such as a spreadsheet's cells.
            return pasteboard.availableType(from: [.string]) != nil && super.readSelection(from: pasteboard, type: .string)
        }
        // Dropped from a note, with the addresses that other apps don't get.
        if let copied = pasteboard.copied, copied.hasAddresses || type.rawValue == NoteCopy.raw {
            let own = NSPasteboard.withUniqueName()
            defer { own.releaseGlobally() }
            own.setString(copied.raw, forType: .string)
            return super.readSelection(from: own, type: .string)
        }
        return super.readSelection(from: pasteboard, type: type)
    }

    private func holdsFiles(_ pasteboard: NSPasteboard) -> Bool {
        pasteboard.availableType(from: [.noteImage] + Self.promises) != nil || !NoteFileItem.items(in: pasteboard).isEmpty
    }

    override func dragOperation(for info: any NSDraggingInfo, type: NSPasteboard.PasteboardType) -> NSDragOperation {
        guard isEditable, type == .noteImage || NoteFileItem.types.contains(type) || Self.promises.contains(type) else { return super.dragOperation(for: info, type: type) }
        return type == .noteImage && info.draggingSource as? NSView === self ? .move : .copy
    }

    override func performDragOperation(_ info: any NSDraggingInfo) -> Bool {
        let pasteboard = info.draggingPasteboard
        guard isEditable, let editor else { return super.performDragOperation(info) }
        let to = NSRange(location: editor.settled(characterIndexForInsertion(at: convert(info.draggingLocation, from: nil))), length: 0)
        if let markdown = pasteboard.string(forType: .noteImage) {
            if info.draggingSource as? NSView === self { AttachmentLink.ids(in: markdown).first.map { editor.move($0, to: to.location) } } else { editor.insert(text: markdown, at: to) }
        } else if info.draggingSource as? NSView !== self, let text = pasteboard.words, text.range(of: AttachmentLink.prefix, options: .caseInsensitive) != nil {
            editor.insert(text: text, at: to)
        } else if holdsFiles(pasteboard) {
            let items = NoteFileItem.items(in: pasteboard)
            if items.isEmpty { receive(pasteboard, at: to) } else { editor.add(items, at: to) }
        } else {
            return super.performDragOperation(info)
        }
        window?.makeFirstResponder(self)
        return true
    }

    /// Files another app makes only once they're dropped, such as Photos' and Mail's.
    private func receive(_ pasteboard: NSPasteboard, at place: NSRange) {
        guard let editor, let receivers = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !receivers.isEmpty else { return }
        guard let folder = try? NoteOpened.newFolder() else { return editor.problem = "That couldn’t be added." }
        let queue = OperationQueue(), key = editor.keepPlace(place)
        // One file for each type a receiver names.
        let drop = NoteDrop(folder: folder, expected: receivers.reduce(0) { $0 + max(1, $1.fileTypes.count) })
        for (i, receiver) in receivers.enumerated() {
            receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                let failed = error != nil
                Task { @MainActor in
                    if failed {
                        editor.problem = "That couldn’t be added."
                        drop.finished([url])
                    } else { drop.files.append((i, url)) }
                    // Those that come together go in together, in the order they were dropped.
                    drop.waiting?.cancel()
                    drop.waiting = Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        guard !Task.isCancelled, !drop.files.isEmpty else { return }
                        let urls = drop.files.sorted { $0.order < $1.order }.map(\.url)
                        drop.files = []
                        // Once they're in the note the copies go.
                        editor.add(urls.map(NoteFileItem.file), at: editor.place(key)) { drop.finished(urls) }
                    }
                }
            }
        }
        // Long enough for a photo to come down from iCloud.
        Task {
            try? await Task.sleep(for: .seconds(600))
            editor.forgetPlace(key)
            // One that's still coming can take its time. Whatever is here after that was never put in.
            try? await Task.sleep(for: .seconds(3000))
            try? FileManager.default.removeItem(at: folder)
        }
    }
}

/// Files on their way from another app, and the folder it makes them in.
final class NoteDrop {
    let folder: URL
    /// How many haven't been dealt with.
    private var left: Int
    var files: [(order: Int, url: URL)] = []
    var waiting: Task<Void, Never>?

    init(folder: URL, expected: Int) { (self.folder, left) = (folder, expected) }

    /// In the note, or never going to be: the copies go, and after the last of them the folder.
    func finished(_ urls: [URL]) {
        // An app that failed may name the folder itself, which the others still need.
        for url in urls where url.standardizedFileURL.path != folder.standardizedFileURL.path { try? FileManager.default.removeItem(at: url) }
        left -= urls.count
        // Only an empty one: an app may make more files than it said.
        if left <= 0 { rmdir(folder.path) }
    }
}

/// An image or file dragged out of a note: a file where it's dropped, and its Markdown for another note.
nonisolated final class NoteFilePromise: NSFilePromiseProvider {
    private var markdown: String?
    /// The provider keeps its delegate weakly.
    private var writer: NoteFileWriter?

    @MainActor static func make(_ spot: NoteFileSpot, files: NoteFiles, markdown: String?) -> NoteFilePromise {
        let writer = NoteFileWriter(spot, files), type = files.record(spot.id).flatMap { UTType(mimeType: $0.mime) } ?? .data
        let promise = NoteFilePromise(fileType: type.identifier, delegate: writer)
        (promise.markdown, promise.writer) = (markdown, writer)
        return promise
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + (markdown == nil ? [] : [.noteImage])
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        type == .noteImage ? [] : super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        type == .noteImage ? markdown : super.pasteboardPropertyList(forType: type)
    }
}

final class NoteFileWriter: NSObject, NSFilePromiseProviderDelegate {
    private let spot: NoteFileSpot
    private let files: NoteFiles

    init(_ spot: NoteFileSpot, _ files: NoteFiles) { (self.spot, self.files) = (spot, files) }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, fileNameForType fileType: String) -> String { NoteExport.fileName(spot.words, for: files.record(spot.id)) }

    func filePromiseProvider(_ provider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping ((any Error)?) -> Void) {
        Task {
            do {
                guard let store = files.store else { throw AttachmentStore.Failure.offline }
                let data = try await store.data(for: spot.id)
                try await Task.detached { try data.write(to: url) }.value
                completionHandler(nil)
            } catch { completionHandler(error) }
        }
    }

    func operationQueue(for provider: NSFilePromiseProvider) -> OperationQueue { .main }
}

/// An image or file as VoiceOver finds it: pressing it opens it, or tries again. Made each time it's asked for, so the
/// same one is known by what it shows.
nonisolated final class NoteFileElement: NSAccessibilityElement {
    private let id: UUID
    private let location: Int
    private let press: @MainActor @Sendable () -> Void

    @MainActor init(_ spot: NoteFileSpot, in page: NoteTextView) {
        (id, location) = (spot.id, spot.range.location)
        press = { [weak page] in page?.pressFile(spot) }
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        MainActor.assumeIsolated { press() }
        return true
    }
    override func isEqual(_ other: Any?) -> Bool { (other as? NoteFileElement).map { $0.id == id && $0.location == location } ?? false }
    override var hash: Int { id.hashValue }
}

/// A checkbox as VoiceOver finds it: pressing it ticks it. Known by its place, as it's made each time it's asked for.
nonisolated final class NoteBoxElement: NSAccessibilityElement {
    private let location: Int
    private let press: @MainActor @Sendable () -> Bool

    @MainActor init(at location: Int, in page: NoteTextView) {
        self.location = location
        press = { [weak page] in
            guard let page, page.isEditable, !page.hasMarkedText() else { return false }
            page.editor?.tick(at: location)
            return true
        }
        super.init()
    }

    override func accessibilityPerformPress() -> Bool {
        let press = press
        return MainActor.assumeIsolated { press() }
    }
    override func isEqual(_ other: Any?) -> Bool { (other as? NoteBoxElement).map { $0.location == location } ?? false }
    override var hash: Int { location }
}

/// What Quick Look's panel is showing.
final class NoteQuickLook: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    static let shared = NoteQuickLook()
    private(set) var url: URL?
    /// How many times something was asked for, so a slow one doesn't replace a later one.
    var asked = 0
    private(set) var id: UUID?
    private var frame: NSRect?
    private var closing: [any NSObjectProtocol] = []

    func show(_ url: URL, id: UUID, from frame: NSRect?) { 
        // The last one's decrypted copy isn't needed any more.
        if let old = self.url, old != url { Self.delete(old) }
        (self.url, self.id, self.frame) = (url, id, frame)
        guard closing.isEmpty else { return }
        closing = [NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: .main) { [weak self] note in
            let isPanel = note.object is QLPreviewPanel
            if isPanel { MainActor.assumeIsolated { self?.closed() } }
        }, NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            // Time for the panel to come back, if it was only away with the app.
            Task { @MainActor in try? await Task.sleep(for: .seconds(1)); self?.closed() }
        }]
    }

    /// Lets go of what was shown and deletes its copy.
    /// - Parameter delay: for "Open with Preview" in the panel, which closes it and only then reads the file.
    func forget(after delay: Duration = .zero) {
        guard let old = url else { return }
        (url, id, frame) = (nil, nil, nil)
        if delay == .zero { Self.delete(old) } else { Task { try? await Task.sleep(for: delay); Self.delete(old) } }
    }

    /// Disconnected: nothing from here stays on screen or on disk, and nothing on its way comes up.
    func end() {
        asked += 1
        forget()
        if QLPreviewPanel.sharedPreviewPanelExists(), QLPreviewPanel.shared().isVisible { QLPreviewPanel.shared().orderOut(nil) }
        NoteOpened.clear()
    }

    private static func delete(_ url: URL) { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

    /// The page takes the panel, or gives it up.
    func control(_ takes: Bool) {
        guard let panel = QLPreviewPanel.shared() else { return }
        panel.dataSource = takes ? self : nil
        panel.delegate = takes ? self : nil
        // Another page may be about to take it.
        if !takes { Task { closed() } }
    }

    /// Closed, or showing something else now.
    private func closed() {
        // It goes away with the app while another is in front, and is still open then, as it is filling the screen.
        guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), NSApp.isActive, !panel.isInFullScreenMode else { return }
        if !panel.isVisible || panel.dataSource == nil { forget(after: .seconds(10)) }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { url == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! { url as NSURL? }
    func previewPanel(_ panel: QLPreviewPanel!, sourceFrameOnScreenFor item: (any QLPreviewItem)!) -> NSRect { frame ?? .zero }
}
