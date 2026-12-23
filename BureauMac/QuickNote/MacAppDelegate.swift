import AppKit
import BureauKit

/// What SwiftUI has no scene for: the Dock icon's menu, and Services › New Bureau Note with Selection in other apps.
final class MacAppDelegate: NSObject, NSApplicationDelegate {
    /// Set as the app starts, before anything can ask.
    static var quickNote: QuickNoteController?
    static var quickEntry: QuickEntryController?

    func applicationDidFinishLaunching(_ notification: Notification) { NSApp.servicesProvider = self }

    /// `bureau://` links from other apps: see `OpenedLinks`.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let app = Self.quickNote?.app else { return }
        // One at a time: a page that opens many gets the first.
        if let url = urls.first { OpenedLinks.open(url, app) }
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard Self.quickNote?.app.library != nil else { return nil }
        let menu = NSMenu()
        for (title, action) in [("New Quick Note", #selector(newQuickNote)), ("New To-Do", #selector(newTodo))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        return menu
    }

    @objc private func newQuickNote() { Self.quickNote?.newNote() }
    @objc private func newTodo() { Self.quickEntry?.show() }

    /// Named in Info.plist's NSServices. The words or files selected in the app in front become a note, shown over it.
    @objc func newNoteWithSelection(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let quickNote = Self.quickNote, quickNote.app.library != nil else {
            error.pointee = "Connect Bureau to your server first."
            NSApp.activate()
            return
        }
        let files = NoteFileItem.items(in: pasteboard)
        // Files come with their names as text too.
        let text = files.isEmpty ? pasteboard.string(forType: .string) : nil
        if !quickNote.newNote(NoteCapture(text: text), files: files) { error.pointee = "There’s nothing there to make a note of." }
    }
}
