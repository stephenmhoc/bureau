import BureauCore
import BureauKit
import SwiftUI

/// An image on a line of its own in a note: `![alt](bureau://attachment/<id>)`.
nonisolated struct NoteImage: Hashable {
    var id: UUID
    var alt: String
}

nonisolated extension NSAttributedString.Key {
    /// A `NoteImage`, on the whole of its line but the line ending. The text view draws it in the room left above the
    /// line's text, which is hidden unless the cursor is on it.
    static let noteImage = NSAttributedString.Key("bureau.noteImage")
    /// An attachment's id, on the words that stand for a file (or an image among other words), to draw a chip behind.
    static let noteFile = NSAttributedString.Key("bureau.noteFile")
}

/// Finds the images and files in a note's text and leaves room for them, over `NoteStyler`'s type. As everywhere, only
/// attributes change.
@MainActor
enum NoteImages {
    /// Above and below an image.
    nonisolated static func margin(_ size: CGFloat) -> CGFloat { (size * 0.4).rounded() }
    /// The room for a file's symbol, before its name.
    nonisolated static func symbolRoom(_ size: CGFloat) -> CGFloat { size * 1.35 }

    private nonisolated static let pattern = try! NSRegularExpression(
        pattern: #"(!?)\[([^\]\n]*)\]\(bureau://attachment/([0-9a-f]{8}-[0-9a-f-]{27})\)"#, options: .caseInsensitive)

    /// The image a line is, if it's nothing else.
    nonisolated static func image(in line: String) -> NoteImage? {
        let line = line.trimmingCharacters(in: .whitespacesAndNewlines) as NSString, whole = NSRange(location: 0, length: line.length)
        guard line.hasPrefix("!["), let m = pattern.firstMatch(in: line as String, range: whole), m.range == whole,
              let id = UUID(uuidString: line.substring(with: m.range(at: 3))) else { return nil }
        return NoteImage(id: id, alt: line.substring(with: m.range(at: 2)))
    }

    /// The first image in a note's text, for its row in a list.
    nonisolated static func first(in text: String) -> UUID? {
        // Most notes have none, and rows ask as they're drawn.
        guard text.range(of: AttachmentLink.prefix, options: .caseInsensitive) != nil else { return nil }
        var found: UUID?
        pattern.enumerateMatches(in: text, range: NSRange(location: 0, length: text.utf16.count)) { m, _, stop in
            guard let m, m.range(at: 1).length > 0, let id = UUID(uuidString: (text as NSString).substring(with: m.range(at: 3))) else { return }
            found = id
            stop.pointee = true
        }
        return found
    }

    /// How large to show an image, in points: a screenshot at its own size, a photo as wide as the page, and nothing much
    /// taller than it's wide. One whose size isn't known yet gets a small space.
    nonisolated static func size(width: Int?, height: Int?, room: CGFloat) -> CGSize {
        guard let width, let height, width > 0, height > 0 else { return CGSize(width: min(room, 320), height: 120) }
        let pixels = CGSize(width: width, height: height)
        // Most are made on a screen with two pixels to a point, but a small one would be too small to see.
        let wide = min(room, max(pixels.width / 2, min(pixels.width, room * 0.4)))
        let scale = min(wide / pixels.width, room * 1.25 / pixels.height)
        return CGSize(width: max(1, (pixels.width * scale).rounded()), height: max(1, (pixels.height * scale).rounded()))
    }

    /// - Parameters:
    ///   - range: where the text was just styled.
    ///   - active: the lines that show their Markdown.
    ///   - skipping: marks lines that are drawn some other way and are left alone, such as a table's.
    ///   - shape: how large to show an attachment.
    static func style(_ storage: NSTextStorage, around range: NSRange, active: NSRange?, styler: NoteStyler, skipping: NSAttributedString.Key? = nil, shape: (UUID) -> CGSize) {
        let s = storage.string as NSString
        guard s.length > 0 else { return }
        let from = min(range.location, s.length), lines = s.lineRange(for: NSRange(location: from, length: min(range.length, s.length - from)))
        var at = s.range(of: AttachmentLink.prefix, options: .caseInsensitive, range: lines).location
        guard at != NSNotFound else { return }
        let hasCode = ["```", "~~~"].contains { s.range(of: $0, options: .literal).location != NSNotFound }
        storage.beginEditing()
        defer { storage.endEditing() }
        while at != NSNotFound {
            var start = 0, end = 0, contents = 0
            s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: at, length: 0))
            let line = NSRange(location: start, length: contents - start), isActive = active.map { $0.location <= contents && NSMaxRange($0) >= start } ?? false
            let skips = skipping.map { storage.attribute($0, at: start, effectiveRange: nil) != nil } ?? false
            if !skips, !(hasCode && MarkdownEditing.isInCode(storage.string, at: start)) {
                if let image = image(in: s.substring(with: line)) {
                    set(storage, image, line, NSRange(location: start, length: end - start), active: isActive, size: styler.size, height: shape(image.id).height)
                } else {
                    chips(storage, s, line, active: isActive, styler: styler)
                }
            }
            at = end < NSMaxRange(lines) ? s.range(of: AttachmentLink.prefix, options: .caseInsensitive, range: NSRange(location: end, length: NSMaxRange(lines) - end)).location : NSNotFound
        }
    }

    private static func set(_ storage: NSTextStorage, _ image: NoteImage, _ line: NSRange, _ whole: NSRange, active: Bool, size: CGFloat, height: CGFloat) {
        let p = NSMutableParagraphStyle(), text = active ? (size * 1.2).rounded() : 0
        p.minimumLineHeight = height + 2 * margin(size) + text
        p.maximumLineHeight = p.minimumLineHeight
        // One line, or each would be as tall as the image.
        p.lineBreakMode = .byClipping
        storage.setAttributes([
            .font: active ? PlatformFont.monospacedSystemFont(ofSize: size * 0.7, weight: .regular) : PlatformFont.systemFont(ofSize: 0.01),
            .foregroundColor: active ? PlatformColor(Palette.muted) : PlatformColor.clear, .paragraphStyle: p,
        ], range: whole)
        storage.addAttribute(.noteImage, value: image, range: line)
    }

    /// A file's name, or an image's in the middle of a line, with room for a symbol before it.
    private static func chips(_ storage: NSTextStorage, _ s: NSString, _ line: NSRange, active: Bool, styler: NoteStyler) {
        for m in pattern.matches(in: s as String, range: line) where m.range(at: 2).length > 0 {
            guard let id = UUID(uuidString: s.substring(with: m.range(at: 3))) else { continue }
            // Between backticks it's code.
            let before = s.substring(with: NSRange(location: line.location, length: m.range.location - line.location))
            guard before.count(where: { $0 == "`" }).isMultiple(of: 2) else { continue }
            let words = m.range(at: 2), open = NSRange(location: m.range.location, length: words.location - m.range.location)
            let close = NSRange(location: NSMaxRange(words), length: NSMaxRange(m.range) - NSMaxRange(words))
            for r in [open, close] {
                storage.removeAttribute(.noteLink, range: r)
                storage.addAttributes(active ? [.foregroundColor: PlatformColor(Palette.checkBorder)]
                    : [.font: PlatformFont.systemFont(ofSize: 0.01), .foregroundColor: PlatformColor.clear], range: r)
            }
            storage.removeAttribute(.noteLink, range: words)
            #if os(macOS)
            storage.removeAttribute(.toolTip, range: words)
            #endif
            storage.addAttributes([.font: PlatformFont.systemFont(ofSize: styler.size * 0.82, weight: .medium), .foregroundColor: PlatformColor(Palette.ink), .noteFile: id], range: words)
            storage.addAttribute(.kern, value: symbolRoom(styler.size), range: NSRange(location: NSMaxRange(open) - 1, length: 1))
            storage.addAttribute(.kern, value: styler.size * 0.45, range: s.rangeOfComposedCharacterSequence(at: NSMaxRange(words) - 1))
        }
    }
}
