import AppKit
import BureauCore
import BureauKit
import BureauPublish
import SwiftUI

/// File › Export as and Share: a note as a file of its own, or on its way to someone.
@MainActor
enum NoteSharing {
    enum Shared {
        case text, file(NoteFileKind), page
        var isPage: Bool { if case .page = self { true } else { false } }
    }

    static func export(_ kind: NoteFileKind, _ host: any NoteHost) {
        guard let editor = host.shownEditor, let window = editor.page.window else { return }
        editor.flush()
        guard let note = editor.note else { return }
        let panel = NSSavePanel(), isFolder = kind == .markdown && !note.attachments.isEmpty
        panel.nameFieldStringValue = NoteFileMaker.name(of: note) + (isFolder ? "" : "." + kind.ending)
        if !isFolder, let type = kind.type { panel.allowedContentTypes = [type] }
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.prompt = "Export"
        if isFolder { panel.message = "A folder with the note and its images and files." }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let place = panel.url else { return }
            Task {
                do {
                    let folder = try NoteOpened.newFolder()
                    defer { try? FileManager.default.removeItem(at: folder) }
                    let made = try await NoteFileMaker.make(kind, of: note, files: editor.files.store, in: folder)
                    try await put(made.url, at: place)
                    if made.missing > 0 { await say("“\(place.lastPathComponent)” isn’t complete.", NoteFileMaker.missing(made.missing), window) }
                } catch { await say("The note couldn’t be exported.", error.localizedDescription, window) }
            }
        }
    }

    /// What was there, which I chose to replace, goes to the Trash if it's a folder: there could be more in it than a note.
    @concurrent nonisolated static func put(_ made: URL, at place: URL) async throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: made.path, isDirectory: &isFolder), isFolder.boolValue else {
            return try Data(contentsOf: made).write(to: place, options: .atomic)
        }
        if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.trashItem(at: place, resultingItemURL: nil) }
        try FileManager.default.copyItem(at: made, to: place)
    }

    static func share(_ kind: Shared, _ editor: NoteEditor) {
        editor.flush()
        guard let note = editor.note else { return }
        share(kind, note, files: editor.files.store, window: editor.page.window)
    }

    static func share(_ kind: Shared, _ note: Note, app: AppModel?, window: NSWindow?) { share(kind, note, files: app?.attachments, window: window) }

    private static func share(_ kind: Shared, _ note: Note, files: AttachmentStore?, window: NSWindow?) {
        guard let window else { return }
        Task {
            do {
                let item: Any, missing: Int, folder: URL?
                switch kind {
                case .text:
                    let made = try await text(of: note, files: files)
                    (item, missing, folder) = (made.text, made.missing, nil)
                case .page:
                    guard let page = note.page, let files else { throw AttachmentStore.Failure.offline }
                    let data = try await files.data(for: page), new = try NoteOpened.newFolder(), url = new.appending(path: NoteExport.fileName(NoteExport.pageWords(note), for: files.attachment(page)))
                    do { try await Task.detached { try data.write(to: url) }.value } catch {
                        try? FileManager.default.removeItem(at: new)
                        throw error
                    }
                    (item, missing, folder) = (url, 0, new)
                case .file(let kind):
                    let new = try NoteOpened.newFolder()
                    do {
                        let made = try await NoteFileMaker.make(kind, of: note, files: files, in: new, zipped: true)
                        (item, missing, folder) = (made.url, made.missing, new)
                    } catch {
                        try? FileManager.default.removeItem(at: new)
                        throw error
                    }
                }
                guard let view = window.contentView, window.isVisible else { return folder.map { try? FileManager.default.removeItem(at: $0) } ?? () }
                if missing > 0, await !say("Not all of this note can be shared.", NoteFileMaker.missing(missing), window, asks: true) {
                    return folder.map { try? FileManager.default.removeItem(at: $0) } ?? ()
                }
                let picker = NSSharingServicePicker(items: [item]), ending = Ending(folder)
                picker.delegate = ending
                sharing = ending
                // Under the toolbar, where its button is.
                let room = view.safeAreaRect
                picker.show(relativeTo: NSRect(x: room.maxX - 60, y: view.isFlipped ? room.minY : room.maxY - 1, width: 1, height: 1), of: view, preferredEdge: view.isFlipped ? .maxY : .minY)
            } catch { await say(kind.isPage ? "The page couldn’t be shared." : "The note couldn’t be shared.", (error as? AttachmentStore.Failure)?.description ?? error.localizedDescription, window) }
        }
    }

    /// A handwritten note's text is what it says and no more: its page goes by itself, or with the text in a PDF.
    static func text(of note: Note, files: AttachmentStore?) async throws -> (text: NSAttributedString, missing: Int) {
        let isPage = note.page != nil, made = try await NoteFileMaker.text(of: note, files: isPage ? nil : files)
        return (made.text, isPage ? 0 : made.missing)
    }

    /// The picker keeps no hold of its delegate.
    private static var sharing: Ending?

    /// Takes the copy away when nothing was chosen. Otherwise whoever has it now may still be reading, and it goes with the
    /// others when Bureau quits.
    private final class Ending: NSObject, NSSharingServicePickerDelegate {
        private let folder: URL?
        init(_ folder: URL?) { self.folder = folder }
        func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
            if service == nil, let folder { try? FileManager.default.removeItem(at: folder) }
        }
    }

    /// - Returns: whether to go on, when that's what it asks.
    @discardableResult
    private static func say(_ title: String, _ words: String, _ window: NSWindow, asks: Bool = false) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = words
        if asks { for button in ["Share Anyway", "Cancel"] { alert.addButton(withTitle: button) } }
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}

/// Share, with what to share the note as.
struct NoteShareMenu: View {
    /// A handwritten note's page can go by itself.
    var hasPage = false
    let share: (NoteSharing.Shared) -> Void

    var body: some View {
        Menu("Share", systemImage: "square.and.arrow.up") {
            if hasPage { Button("Page Image…") { share(.page) } }
            Button("Text…") { share(.text) }
            Button(hasPage ? "Page and Text (PDF)…" : "PDF…") { share(.file(.pdf)) }
            Button("Markdown…") { share(.file(.markdown)) }
        }
    }
}

/// The toolbar's.
struct NoteShareButton: View {
    let editor: NoteEditor
    var body: some View { NoteShareMenu(hasPage: editor.note?.page != nil) { NoteSharing.share($0, editor) }.menuIndicator(.hidden).help("Share") }
}
