import BureauCore
import BureauKit
import Foundation

/// What's copied from notes. Bureau gets the Markdown just as it is, in types of its own. Any other app gets the same words
/// without the addresses that only mean something here, one of which can hold a key.
nonisolated enum NoteCopy {
    /// The words as they're written, for pasting as plain text.
    static let raw = "com.merimerimeri.bureau.markdown"
    /// The same as Markdown of its own: words from the middle of something bold are bold. One type for a note's text and one for a
    /// cell's, where a `-` at the start of a line is only that.
    static let note = "com.merimerimeri.bureau.note-text", cell = "com.merimerimeri.bureau.cell-text"

    static func outside(_ markdown: String) -> String {
        // An image or a file is its words.
        var out = RecordLink.shareable(markdown.replacingOccurrences(of: #"!?\[([^\]\n]*)\]\(<?bureau://attachment/[^)\s]*\)"#, with: "$1", options: [.regularExpression, .caseInsensitive]))
        // Taking one away can bring the ends of another together.
        while case let less = RecordLink.withoutAddresses(out), less != out { out = less }
        return out
    }

    /// For a title, which is only words.
    static func title(_ words: String) -> [(type: String, text: String)] { [(raw, words)] + plain(words) }

    /// The pasteboard's types and what goes in each.
    static func items(_ text: String, _ range: NSRange, isCell: Bool = false) -> [(type: String, text: String)] {
        guard range.length > 0 else { return [] }
        let words = (text as NSString).substring(with: range)
        let plain = plain(words)
        return [(raw, words), (isCell ? cell : note, MarkdownEditing.markdown(text, range))] + (plain.isEmpty ? [] : plain + [("public.html", MarkdownEditing.formatted(text, range))])
    }

    /// Nothing at all for only an address, so that there isn't an empty text to paste.
    fileprivate static func plain(_ markdown: String) -> [(type: String, text: String)] {
        let words = outside(markdown)
        return words.isEmpty ? [] : [("public.utf8-plain-text", words)]
    }

    /// What was copied in Bureau, when it was.
    struct Copied {
        var raw: String
        var markdown: String
        var isCell: Bool

        /// - Parameter read: what the pasteboard has of a type.
        init?(_ read: (String) -> String?) {
            guard let raw = read(NoteCopy.raw) else { return nil }
            let cell = read(NoteCopy.cell)
            (self.raw, markdown, isCell) = (raw, cell ?? read(NoteCopy.note) ?? raw, cell != nil)
        }

        /// To go in as formatted text does, where that loses nothing.
        var rich: RichText? {
            let rich = RichText(markdown: markdown)
            return rich.isPlain || rich.markdown() != markdown ? nil : rich
        }
        /// Whether its addresses are only in Bureau's own types.
        var hasAddresses: Bool { NoteCopy.outside(raw) != raw }
    }
}

#if os(macOS)
import AppKit

extension NSPasteboard {
    var copied: NoteCopy.Copied? { NoteCopy.Copied { string(forType: .init($0)) } }
    /// Words as they came, with the addresses that only Bureau is given.
    var words: String? { if let copied, copied.hasAddresses { copied.raw } else { string(forType: .string) } }

    /// For a text view's `writeSelection`. nil for a type that isn't among the items.
    func write(_ items: [(type: String, text: String)], as type: PasteboardType) -> Bool? {
        // The text view offers the old name of the same type.
        let type = type.rawValue == "NSStringPboardType" ? .string : type
        guard type == .string || type == .html || type.rawValue.hasPrefix("com.merimerimeri.") else { return nil }
        return items.first { $0.type == type.rawValue }.map { setString($0.text, forType: type) } ?? false
    }

    /// Some Markdown, for Bureau and for other apps.
    /// - Parameter plain: what's in the plain text, if that's written another way.
    func setMarkdown(_ markdown: String, plain: String? = nil, html: String? = nil) {
        clearContents()
        for (type, text) in [(NoteCopy.raw, markdown), (NoteCopy.note, markdown)] + NoteCopy.plain(plain ?? markdown) { setString(text, forType: .init(type)) }
        if let html { setString(html, forType: .html) }
    }
}
#else
import UIKit

extension UITextView {
    /// Dragging and the system's Share and the like take the words as they are, so not where one is a setup link, which holds a
    /// key. It can still be copied for Bureau.
    func holdsSetupLink(_ range: NSRange) -> Bool {
        guard let text, range.length > 0, NSMaxRange(range) <= text.utf16.count else { return false }
        return RecordLink.hasSetupLink((text as NSString).substring(with: range))
    }

    /// The system's own edit menu, without what would send a setup link to another app.
    func safe(_ actions: [UIMenuElement], for range: NSRange) -> [UIMenuElement] {
        holdsSetupLink(range) ? actions.filter { ($0 as? UIMenu)?.identifier == .standardEdit } : actions
    }

    func safe(_ drag: UITextDragRequest) -> [UIDragItem] {
        let from = offset(from: beginningOfDocument, to: drag.dragRange.start), to = offset(from: beginningOfDocument, to: drag.dragRange.end)
        return holdsSetupLink(NSRange(location: from, length: to - from)) ? [] : drag.suggestedItems
    }
}

extension UIPasteboard {
    var copied: NoteCopy.Copied? { NoteCopy.Copied { data(forPasteboardType: $0).map { String(decoding: $0, as: UTF8.self) } } }
    /// Words as they came, with the addresses that only Bureau is given.
    var words: String? { if let copied, copied.hasAddresses { copied.raw } else { string } }
    /// Without reading them, which iOS would ask about. An address of Bureau's alone is only in its own types.
    var hasWords: Bool { hasStrings || contains(pasteboardTypes: [NoteCopy.raw]) }

    func set(_ items: [(type: String, text: String)]) { setItems([Dictionary(uniqueKeysWithValues: items.map { ($0.type, Data($0.text.utf8)) })]) }

    /// Some Markdown, for Bureau and for other apps.
    func setMarkdown(_ markdown: String) { set([(NoteCopy.raw, markdown), (NoteCopy.note, markdown)] + NoteCopy.plain(markdown)) }
}
#endif
