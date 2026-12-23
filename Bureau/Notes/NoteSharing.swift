import BureauKit
import BureauPublish
import LinkPresentation
import SwiftUI

/// A note on its way to the share sheet or a printer.
struct NoteShare: Equatable {
    /// `page` is a handwritten note's image alone, and `words` what it says alone.
    enum Kind { case text, pdf, markdown, print, page, words }
    var note: UUID
    var kind: Kind
    /// What an iPad's sheet points at, in the window. nil is the note's More button.
    var place: CGRect?
}

extension ScreenModel {
    func share(_ id: UUID, as kind: NoteShare.Kind, from place: CGRect? = nil) {
        flushEdits()
        noteShare = NoteShare(note: id, kind: kind, place: place)
    }
}

/// Makes what's shared, saying so when it takes a moment, and hands it over.
struct NoteSharer: ViewModifier {
    let model: ScreenModel
    @Environment(AppModel.self) private var app
    @State private var isSlow = false

    func body(content: Content) -> some View {
        content
            .overlay { if isSlow { ProgressView().controlSize(.large).padding(28).glassEffect(.regular, in: .rect(cornerRadius: 22)).accessibilityLabel("Preparing") } }
            .task(id: model.noteShare) {
                guard let share = model.noteShare, let note = model.library.snapshot.note(share.note) else { model.noteShare = nil; return }
                let slow = Task { try await Task.sleep(for: .milliseconds(400)); isSlow = true }
                var ready: (() -> Void)?
                do { ready = try await Self.make(share, note, app.attachments) } catch is CancellationError {} catch {
                    ready = { Self.top?.present(NoteFile.alert("Couldn’t share this note", error), animated: true) }
                }
                slow.cancel()
                isSlow = false
                guard !Task.isCancelled else { return }
                model.noteShare = nil
                ready?()
            }
    }

    /// Gives what shows it, once it's made.
    private static func make(_ share: NoteShare, _ note: Note, _ files: AttachmentStore?) async throws -> () -> Void {
        let kind = share.kind, place = share.place
        if kind == .page {
            guard let page = note.page, let files else { throw AttachmentStore.Failure.missing }
            let copy = try await NoteFile.copy(page, named: NoteExport.pageWords(note), files: files)
            return { sheet([copy.url], copy, place) }
        }
        if kind == .text || kind == .words {
            // Without the files, no image goes along, which is what was asked for.
            let made = try await NoteFileMaker.text(of: note, files: kind == .text ? files : nil)
            return { say(kind == .text ? made.missing : 0) { sheet([SharedText(made.text, title: NoteFileMaker.title(of: note))], nil, place) } }
        }
        let folder = try NoteFile.newFolder()
        do {
            let made = try await NoteFileMaker.make(kind == .markdown ? .markdown : .pdf, of: note, files: files, in: folder, zipped: true), copy = NoteFile.Copy(made.url)
            return { say(made.missing) { if kind == .print { printed(copy, NoteFileMaker.title(of: note)) } else { sheet([copy.url], copy, place) } } }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// First what's left out, if anything is.
    private static func say(_ missing: Int, then go: @escaping () -> Void) {
        guard missing > 0 else { return go() }
        let alert = UIAlertController(title: "Not all of this note is here", message: NoteFileMaker.missing(missing), preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        alert.addAction(UIAlertAction(title: "Continue", style: .default) { _ in go() })
        top?.present(alert, animated: true)
    }

    private static func sheet(_ items: [Any], _ copy: NoteFile.Copy?, _ place: CGRect?) {
        guard let top else { return }
        let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
        copy?.keep(with: sheet)
        sheet.popoverPresentationController?.sourceView = top.view
        sheet.popoverPresentationController?.sourceRect = place.map { top.view.convert($0, from: nil) } ?? corner(top.view)
        top.present(sheet, animated: true)
    }

    private static func printed(_ copy: NoteFile.Copy, _ title: String) {
        guard let top else { return }
        let info = UIPrintInfo(dictionary: nil), printer = UIPrintInteractionController.shared
        info.jobName = title
        info.outputType = .general
        printer.printInfo = info
        printer.printingItem = copy.url
        // Holds the copy until it's printed.
        let done: UIPrintInteractionController.CompletionHandler = { _, _, _ in _ = copy }
        if top.traitCollection.userInterfaceIdiom == .pad { printer.present(from: corner(top.view), in: top.view, animated: true, completionHandler: done) }
        else { printer.present(animated: true, completionHandler: done) }
    }

    /// Under the note's More button.
    private static func corner(_ view: UIView) -> CGRect { CGRect(x: view.bounds.maxX - 42, y: view.safeAreaInsets.top + 52, width: 1, height: 1) }

    private static var top: UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        var top = (scenes.first { $0.activationState == .foregroundActive } ?? scenes.first)?.keyWindow?.rootViewController
        while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
        return top
    }
}

/// The text of a note, with its title for the sheet and for a message's subject.
private final class SharedText: NSObject, UIActivityItemSource {
    private let text: NSAttributedString, title: String

    init(_ text: NSAttributedString, title: String) { (self.text, self.title) = (text, title) }

    func activityViewControllerPlaceholderItem(_ controller: UIActivityViewController) -> Any { text }
    func activityViewController(_ controller: UIActivityViewController, itemForActivityType type: UIActivity.ActivityType?) -> Any? { text }
    func activityViewController(_ controller: UIActivityViewController, subjectForActivityType type: UIActivity.ActivityType?) -> String { title }

    func activityViewControllerLinkMetadata(_ controller: UIActivityViewController) -> LPLinkMetadata? {
        let data = LPLinkMetadata()
        data.title = title
        return data
    }
}
