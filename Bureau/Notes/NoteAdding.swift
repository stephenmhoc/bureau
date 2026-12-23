import BureauCore
import BureauKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// A place in a note's text that stays where it is while the text around it changes, for what arrives a little later.
final class NoteSpot {
    fileprivate(set) var location: Int
    fileprivate var isAfterImage = false
    /// Whether it's where some words start, which go along when something's put in just before them.
    private let isStart: Bool
    init(_ location: Int, isStart: Bool = false) { (self.location, self.isStart) = (location, isStart) }

    /// - Parameter range: what's there now in place of what was, `delta` longer.
    func follow(_ range: NSRange, _ delta: Int) {
        if range.location < location || isStart && range.location == location && delta == range.length { location = max(range.location, location + delta) }
    }
}

/// Something to put in a note, from a picker, the pasteboard or a drag.
enum NoteAddition {
    /// `file` is a copy made for this, and is deleted once it's read.
    case provider(NSItemProvider), file(URL), photo(UIImage), coming(AsyncThrowingStream<Loaded, any Error>)

    struct Loaded: Sendable { var data: Data; var name: String; var type: UTType }

    enum Failure: LocalizedError {
        case unreadable
        var errorDescription: String? { "It couldn’t be read." }
    }

    /// Images are made smaller before they're kept, so they may start out larger.
    nonisolated private static func read(_ url: URL, name: String?, type: UTType) throws -> Loaded {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= (type.conforms(to: .image) ? 200 << 20 : Blob.maxPlainBytes) else { throw AttachmentStore.Failure.tooLarge }
        return Loaded(data: try Data(contentsOf: url), name: name ?? url.lastPathComponent, type: type)
    }

    func load() async throws -> Loaded {
        switch self {
        case .photo(let image):
            return try await Task.detached {
                guard let data = image.jpegData(compressionQuality: 0.9) else { throw Failure.unreadable }
                return Loaded(data: data, name: "", type: .jpeg)
            }.value
        case .file(let url):
            return try await Task.detached {
                // The picker's copy, which nothing else takes away.
                defer { try? FileManager.default.removeItem(at: url) }
                return try Self.read(url, name: nil, type: UTType(filenameExtension: url.pathExtension) ?? .data)
            }.value
        case .provider(let p): return try await Self.begin(p).load()
        case .coming(let stream):
            for try await loaded in stream { return loaded }
            throw Failure.unreadable
        }
    }

    /// Asks for it now, to be waited for later. What's dropped can only be asked for during the drop.
    static func begin(_ p: NSItemProvider) -> NoteAddition {
        let (stream, coming) = AsyncThrowingStream<Loaded, any Error>.makeStream()
        guard let type = type(of: p) else { coming.finish(throwing: Failure.unreadable); return .coming(stream) }
        let name = p.suggestedName.map { ($0 as NSString).pathExtension.isEmpty ? $0 + (type.preferredFilenameExtension.map { "." + $0 } ?? "") : $0 }
        _ = p.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable url, error in
            // The file is only there until this returns.
            do {
                guard let url else { throw error ?? Failure.unreadable }
                coming.yield(try read(url, name: name, type: type))
                coming.finish()
            } catch { coming.finish(throwing: error) }
        }
        return .coming(stream)
    }

    /// The best of what it comes as: an image if it can be one, or else a file that isn't just words or a link.
    static func type(of p: NSItemProvider) -> UTType? {
        let types = p.registeredTypeIdentifiers.compactMap { UTType($0) }
        if let image = types.first(where: { $0.conforms(to: .image) }) { return image }
        guard !types.contains(where: { $0.conforms(to: .url) && !$0.conforms(to: .fileURL) || $0.conforms(to: .plainText) && p.suggestedName == nil || $0.conforms(to: .rtf) && p.suggestedName == nil }) else { return nil }
        return types.first { $0.conforms(to: .data) && !$0.conforms(to: .url) }
    }
}

// MARK: Adding images and files

extension NoteEditor {
    /// From the format bar.
    enum Source { case photos, camera, files }

    var presenter: UIViewController? {
        var top = view.window?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }

    func pick(_ source: Source) {
        guard !isReadOnly, let presenter else { return }
        let picker = NotePicker { [weak self, spot = spot(view.selectedRange.location)] in self?.add($0, at: spot) }
        self.picker = picker
        presenter.present(picker.controller(for: source), animated: true)
    }

    /// Adds each in turn, on lines of their own. Typing goes on meanwhile.
    func add(_ additions: [NoteAddition], at spot: NoteSpot) {
        guard !additions.isEmpty, !isReadOnly else { return }
        guard let files else { return report(1, of: 1, AttachmentStore.Failure.missing) }
        adding += additions.count
        Task {
            var failures = 0, last: (any Error)?
            for a in additions {
                do {
                    let loaded = try await a.load()
                    if isHere {
                        let markdown = if loaded.type.conforms(to: .image) { try await files.addImage(loaded.data, to: id).markdown } else {
                            try await files.addFile(loaded.data, name: loaded.name, mime: loaded.type.preferredMIMEType ?? "application/octet-stream", to: id).markdown
                        }
                        // An input method's text isn't disturbed.
                        while view.markedTextRange != nil || view.title.markedTextRange != nil || tables.isComposing { try await Task.sleep(for: .milliseconds(100)) }
                        if isHere { insert(markdown, at: spot) }
                    }
                } catch { (failures, last) = (failures + 1, error) }
                finishedAdding()
            }
            if let last { report(failures, of: additions.count, last) }
        }
    }

    /// Whether the note is still there to be added to: it may have been deleted while something was on its way.
    private var isHere: Bool { library.snapshot.note(id) != nil }

    private func report(_ failures: Int, of count: Int, _ error: any Error) {
        let title = count == 1 ? "Couldn’t add it" : failures == count ? "Couldn’t add them" : "Couldn’t add \(failures) of \(count)"
        let why = (error as? AttachmentStore.Failure)?.description ?? (error as? NoteAddition.Failure)?.localizedDescription ?? "Try again in a moment."
        let alert = UIAlertController(title: title, message: why, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter?.present(alert, animated: true)
    }

    /// The edit that puts an image on a line of its own: in place of a blank line, or else under the line at a place, with one
    /// blank between, as Markdown wants a paragraph. The cursor goes to the line after.
    static func insertion(of markdown: String, into text: String, at location: Int) -> TextEdit {
        let s = text as NSString
        var start = 0, end = 0, contents = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: min(location, s.length), length: 0))
        let line = s.substring(with: NSRange(location: start, length: contents - start)), isBlank = line.allSatisfy(\.isWhitespace)
        let at = isBlank ? NSRange(location: start, length: contents - start) : NSRange(location: contents, length: 0)
        let before = isBlank ? "" : NoteImages.image(in: line) != nil ? "\n" : "\n\n"
        // There's a line after it already unless this is the last.
        let new = before + markdown + (end == contents ? "\n" : "")
        return TextEdit(at, new, selection: NSRange(location: at.location + (before + markdown).utf16.count + 1, length: 0))
    }

    private func insert(_ markdown: String, at spot: NoteSpot) {
        // A word being composed is finished first, or this would land in the middle of it.
        finishComposing()
        // Under a table rather than in its Markdown.
        let table = NoteTables.table(at: spot.location, in: view.textStorage).map { $0.range.location + $0.grid.table.contents.length }
        var edit = Self.insertion(of: markdown, into: view.text, at: table ?? spot.location)
        let next = edit.selection!.location, selection = view.selectedRange
        // Gone on typing somewhere else, my cursor stays there. After an image it waits on the line under it.
        if selection.length > 0 || table != nil || !(spot.location...spot.location + (spot.isAfterImage ? 1 : 0)).contains(selection.location) {
            edit.selection = Self.moved(selection, by: edit)
        }
        apply(edit, name: "Add Image")
        // The next goes right under this one, before whatever was there.
        (spot.location, spot.isAfterImage) = (next - 1, true)
    }

    // MARK: Pasting and dropping

    /// What a paste or a drag has for a note besides words. Empty when it's words, which go in as they always do.
    static func additions(_ providers: [NSItemProvider]) -> [NoteAddition] { providers.filter { NoteAddition.type(of: $0) != nil }.map { .provider($0) } }

    func pasteFiles() -> Bool {
        let board = UIPasteboard.general
        // A paragraph copied with a picture in it is words first; an image copied from a web page may have its address too.
        guard !isReadOnly, !board.hasStrings || board.hasImages && board.hasURLs else { return false }
        let found = Self.additions(board.itemProviders)
        guard !found.isEmpty else { return false }
        add(found, at: spot(view.selectedRange.location))
        return true
    }
}

extension NoteEditor: UITextDropDelegate {
    func textDroppableView(_ view: any UIView & UITextDroppable, proposalForDrop drop: any UITextDropRequest) -> UITextDropProposal {
        guard !isReadOnly, !drop.isSameView, !Self.additions(drop.dropSession.items.map(\.itemProvider)).isEmpty else { return drop.suggestedProposal }
        let proposal = UITextDropProposal(operation: .copy)
        proposal.dropPerformer = .delegate
        return proposal
    }

    func textDroppableView(_ view: any UIView & UITextDroppable, willPerformDrop drop: any UITextDropRequest) {
        guard !isReadOnly, !drop.isSameView else { return }
        let found = drop.dropSession.items.map(\.itemProvider).filter { NoteAddition.type(of: $0) != nil }.map(NoteAddition.begin)
        if !found.isEmpty { add(found, at: spot(self.view.offset(from: self.view.beginningOfDocument, to: drop.dropPosition))) }
    }
}

/// Shows one of the system's pickers and hands over what was picked. Bureau sees nothing else, so none of them asks first.
final class NotePicker: NSObject, PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    private let picked: ([NoteAddition]) -> Void
    init(_ picked: @escaping ([NoteAddition]) -> Void) { self.picked = picked }

    static var hasCamera: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func controller(for source: NoteEditor.Source) -> UIViewController {
        switch source {
        case .photos:
            var c = PHPickerConfiguration()
            c.filter = .images
            c.selectionLimit = 20
            c.selection = .ordered
            c.preferredAssetRepresentationMode = .current
            let picker = PHPickerViewController(configuration: c)
            picker.delegate = self
            return picker
        case .camera:
            let picker = UIImagePickerController()
            picker.sourceType = .camera
            picker.delegate = self
            return picker
        case .files:
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.item], asCopy: true)
            picker.allowsMultipleSelection = true
            picker.delegate = self
            return picker
        }
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        picked(results.map { .provider($0.itemProvider) })
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { picked(urls.map { .file($0) }) }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        if let image = info[.originalImage] as? UIImage { picked([.photo(image)]) }
    }
}

/// Said while images are being read, which takes a moment for large ones, and longer for a photo that's still in iCloud.
struct AddingPill: View {
    let count: Int
    @State private var shows = false

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(count == 1 ? "Adding…" : "Adding \(count)…").font(.subheadline.weight(.medium)).foregroundStyle(Palette.ink)
        }
        .padding(.horizontal, 16).frame(minHeight: 38)
        .modifier(MockupGlass(shape: .capsule))
        .opacity(shows ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(500))
            withAnimation(.easeOut(duration: 0.2)) { shows = true }
        }
    }
}
