import AppKit

extension NoteTables {
    /// Sets the tables to the page the text is on. One too wide for it is left as it was written.
    static func style(_ storage: NSTextStorage, around range: NSRange, active: NSRange?, styler: NoteStyler) {
        let room = storage.layoutManagers.first?.textContainers.first?.size.width ?? 0
        style(storage, around: range, active: active, styler: styler, room: room > 0 ? room : NoteTextView.measure(styler.size))
    }
}
