import AppKit
import BureauCore
import BureauKit
import BureauPublish

/// A note on paper: its title and text as they look on screen, in black on white, with boxes, bullets and quotes drawn.
@MainActor
enum NotePrint {
    /// - Parameter pageOnly: a handwritten note's page without its title or transcript.
    static func print(_ note: Note, pageOnly: Bool = false, app: AppModel?, window: NSWindow?) {
        let name = NoteFileMaker.title(of: note), pageName = NoteExport.pageWords(note)
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        let width = info.paperSize.width - info.leftMargin - info.rightMargin, files = NoteFiles(app: app)
        files.room = width
        // An image isn't cut in two by the end of a page.
        files.tallest = max(100, info.paperSize.height - info.topMargin - info.bottomMargin - 40)
        let hasWindow = window != nil
        Task { [weak window] in
            await files.loadAll(in: body(of: note, pageOnly: pageOnly), scale: 3)
            // Closed while the images loaded.
            if hasWindow, window?.isVisible != true { return }
            let op = NSPrintOperation(view: view(for: note, pageOnly: pageOnly, width: width, files: files), printInfo: info)
            op.jobTitle = pageOnly ? pageName : name
            if let window { op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { op.run() }
        }
    }

    /// A handwritten note's page comes first, as an image in the text would. As it was written: black on white.
    private static func body(of note: Note, pageOnly: Bool) -> String {
        guard let page = note.page.map({ AttachmentLink.markdown($0, alt: "", isImage: true) }) else { return note.body }
        return pageOnly ? page : page + "\n\n" + note.body
    }

    /// - Parameter files: with the note's images already loaded.
    static func view(for note: Note, pageOnly: Bool = false, width: CGFloat, files: NoteFiles? = nil) -> NSTextView {
        // Without the blank lines at the end: one after an image would be as tall as the image.
        // On paper or in a PDF a link into Bureau goes nowhere, and a PDF would keep its address.
        let body = String(RecordLink.shareable(body(of: note, pageOnly: pageOnly)).reversed().drop(while: \.isWhitespace).reversed())
        let size: CGFloat = 12, marks = NoteLayoutManager(), storage = NSTextStorage(string: body)
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        marks.size = size
        marks.files = files
        storage.addLayoutManager(marks)
        marks.addTextContainer(container)
        let view = NotePaper(frame: NSRect(x: 0, y: 0, width: width, height: 1), textContainer: container)
        view.files = files
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = .zero
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        view.isEditable = false
        let styler = NoteStyler(size: size)
        styler.style(storage, active: nil)
        NoteTables.style(storage, around: NSRange(location: 0, length: storage.length), styler: styler, room: width, fits: true)
        if let files { NoteImages.style(storage, around: NSRange(location: 0, length: storage.length), active: nil, styler: styler, skipping: .noteTable, shape: files.shape) }
        let title = pageOnly ? "" : RecordLink.withoutAddresses(note.title)
        if !title.isEmpty {
            var d = NSFont.systemFont(ofSize: 21, weight: .semibold).fontDescriptor
            d = d.withDesign(.serif) ?? d
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 10
            storage.insert(NSAttributedString(string: title + "\n", attributes: [
                .font: NSFont(descriptor: d, size: 21) ?? .systemFont(ofSize: 21, weight: .semibold), .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
            ]), at: 0)
        }
        marks.ensureLayout(for: container)
        view.sizeToFit()
        return view
    }
}

/// Keeps the images while the page is printed.
private final class NotePaper: NSTextView {
    var files: NoteFiles?
}
