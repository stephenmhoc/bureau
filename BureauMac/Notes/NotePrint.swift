import AppKit
import BureauKit

/// A note on paper: its title and text as they look on screen, in black on white, with boxes, bullets and quotes drawn.
@MainActor
enum NotePrint {
    static func print(_ note: Note, window: NSWindow?) {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isVerticallyCentered = false
        let op = NSPrintOperation(view: view(for: note, width: info.paperSize.width - info.leftMargin - info.rightMargin), printInfo: info)
        op.jobTitle = note.displayTitle
        if let window { op.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil) } else { op.run() }
    }

    static func view(for note: Note, width: CGFloat) -> NSTextView {
        let size: CGFloat = 12, marks = NoteLayoutManager(), storage = NSTextStorage(string: note.body)
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        marks.size = size
        storage.addLayoutManager(marks)
        marks.addTextContainer(container)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 1), textContainer: container)
        view.appearance = NSAppearance(named: .aqua)
        view.textContainerInset = .zero
        view.isVerticallyResizable = true
        view.maxSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        view.isEditable = false
        let styler = NoteStyler(size: size)
        styler.style(storage, active: nil)
        NoteTables.style(storage, around: NSRange(location: 0, length: storage.length), active: nil, styler: styler)
        if !note.title.isEmpty {
            var d = NSFont.systemFont(ofSize: 21, weight: .semibold).fontDescriptor
            d = d.withDesign(.serif) ?? d
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 10
            storage.insert(NSAttributedString(string: note.title + "\n", attributes: [
                .font: NSFont(descriptor: d, size: 21) ?? .systemFont(ofSize: 21, weight: .semibold), .foregroundColor: NSColor.black, .paragraphStyle: paragraph,
            ]), at: 0)
        }
        marks.ensureLayout(for: container)
        view.sizeToFit()
        return view
    }
}
