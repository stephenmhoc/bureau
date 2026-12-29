import AppKit
import BureauKit
import SwiftUI

/// Quick Note: a small page over whatever app is in front, opened with a global shortcut, from the Dock or with a
/// selection from another app. It's a real note from the first letter, in the real editor, so there's nothing to save: Esc,
/// ⌘W or the shortcut puts it away, and one left blank is gone.
@MainActor
@Observable
final class QuickNoteController {
    /// The note in the panel.
    private(set) var model: NoteWindowModel?
    /// The same while the panel has the keyboard, for the menus: it's no scene of SwiftUI's, so `FocusedValue` can't find it.
    private(set) var host: NoteHostBox?
    /// Opens a note in a window of its own.
    @ObservationIgnored var openWindow: (UUID) -> Void = { _ in }
    @ObservationIgnored var openMainWindow: () -> Void = {}
    @ObservationIgnored private(set) var panel: QuickNotePanel?
    @ObservationIgnored let app: AppModel
    /// How long a note is kept for the window it's on its way to.
    @ObservationIgnored var handoff = Duration.seconds(2)
    /// The last one, and when it was put away.
    @ObservationIgnored private var last: (id: UUID, at: Date)?

    /// Opened again within this long, it goes on with the same note, as Apple Notes does.
    static let resumes: TimeInterval = 5 * 60

    init(app: AppModel) { self.app = app }

    /// The shortcut: opens it, comes back to it, or puts it away.
    func toggle(now: Date = .now) {
        if let panel, panel.isVisible, panel.isKeyWindow { close(now: now) } else { show(now: now) }
    }

    func show(now: Date = .now) {
        guard let library = app.library else { NSApp.activate(); return }
        if model == nil {
            if let last, now.timeIntervalSince(last.at) < Self.resumes, library.snapshot.note(last.id) != nil { open(last.id, in: library) } else { newNote() }
        }
        present()
    }

    /// Another blank one, in place of what's shown, which stays among the notes.
    func newNote() {
        guard let library = app.library else { NSApp.activate(); return }
        // One still blank is as good as another.
        if let editor = model?.noteEditor, editor.session.title.isEmpty, editor.session.text.isEmpty { editor.focus(); return present() }
        guard let id = library.addNote() else { return }
        open(id, in: library)
        present()
    }

    /// A new note of a selection from another app, already saved, or of the images and files chosen there.
    /// - Returns: false when there's nothing to make one of, or nowhere to keep it.
    func newNote(_ capture: NoteCapture, files: [NoteFileItem] = []) -> Bool {
        guard let library = app.library, !capture.isEmpty || !files.isEmpty,
              let id = library.addNote(capture.title, body: capture.markdown(isNew: true)) else { return false }
        open(id, in: library)
        present()
        guard let editor = model?.noteEditor else { return true }
        // Writing goes on after it.
        let end = NSRange(location: (editor.text as NSString).length, length: 0)
        editor.page.setSelectedRange(end)
        if !files.isEmpty { editor.add(files, at: end) }
        return true
    }

    func close(now: Date = .now) {
        panel?.orderOut(nil)
        host = nil
        if let id = model?.noteEditor?.id { last = (id, now) }
        leave()
    }

    /// Goes on with it in a full window.
    func openInWindow() {
        guard let editor = model?.noteEditor else { return }
        // Kept until the window has it, or a blank one would be taken away in between.
        let session = editor.session
        session.opened()
        let id = editor.id
        close()
        last = nil
        NSApp.activate()
        openWindow(id)
        Task { [handoff] in
            try? await Task.sleep(for: handoff)
            session.close()
        }
    }

    private func open(_ id: UUID, in library: Library) {
        leave()
        guard let session = library.noteSession(id) else { return }
        let panel = self.panel ?? QuickNotePanel(self)
        self.panel = panel
        // Another note's changes aren't this one's to undo.
        panel.undoManager?.removeAllActions()
        let editor = NoteEditor(session, in: library, app: app), m = NoteWindowModel(editor, in: library, app: app)
        m.undo = panel.undoManager
        editor.onEscape = { [weak self] in self?.close() }
        editor.onOpenTodo = { [weak self] todo in self?.inMainWindow { $0.reveal(todo) } }
        editor.onOpenList = { [weak self] list in self?.inMainWindow { $0.go(to: list) } }
        editor.followsLinks { [weak self] in self?.inMainWindow($0) }
        editor.onShowHistory = { [weak m] in m?.showsNoteHistory = true }
        editor.undoManager = { [weak m] in m?.undo }
        model = m
        if panel.isKeyWindow { host = NoteHostBox(m) }
        editor.focus()
    }

    private func leave() {
        model?.close()
        model = nil
    }

    private func inMainWindow(_ command: @escaping (WindowModel) -> Void) {
        NSApp.activate()
        app.run(command, openWindow: openMainWindow)
    }

    private func present() {
        guard let panel, model != nil else { return }
        panel.makeKeyAndOrderFront(nil)
    }

    /// Deleted here or elsewhere, or its library disconnected.
    fileprivate func leaveIfGone() {
        guard let model else { return }
        if app.library !== model.library || model.leaveIfGone() { close(); last = nil }
    }

    fileprivate func keyChanged(_ isKey: Bool) {
        host = isKey ? model.map(NoteHostBox.init) : nil
        if !isKey { model?.noteEditor?.flush() }
    }
}

final class QuickNotePanel: NSPanel {
    private weak var controller: QuickNoteController?

    init(_ controller: QuickNoteController) {
        self.controller = controller
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: 360),
                   styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        isFloatingPanel = true
        level = .floating
        // Over full-screen apps too, and in every space until it's put away.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        title = "Quick Note"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        toolbarStyle = .unifiedCompact
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        contentMinSize = NSSize(width: 320, height: 220)
        let hosting = NSHostingView(rootView: QuickNoteView(controller: controller).environment(controller.app))
        hosting.sceneBridgingOptions = [.toolbars]
        hosting.sizingOptions = []
        contentView = hosting
        setContentSize(NSSize(width: 400, height: 360))
        // The bottom corner is where Apple's opens, out of the way of what's being read. After that, wherever it's put.
        if !setFrameUsingName(Self.frameName), let screen = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: screen.maxX - frame.width - 24, y: screen.minY + 24))
        }
        setFrameAutosaveName(Self.frameName)
    }

    private static let frameName = "QuickNote"

    override var canBecomeKey: Bool { true }

    /// Its close button, ⌘W, and Esc where nothing else takes it.
    override func close() { controller?.close() }
    override func performClose(_ sender: Any?) { close() }
    override func cancelOperation(_ sender: Any?) { close() }

    /// SwiftUI's menus follow its own windows: over this one they'd still act on the window behind, and ⌘T would move a to-do
    /// there. So a shortcut is the note's here, or one that's the same everywhere, or else goes to the text as any key does.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, event.modifierFlags.contains(.command), let controller, let editor = controller.model?.noteEditor
        else { return super.performKeyEquivalent(with: event) }
        let key = event.characters(byApplyingModifiers: [])?.lowercased() ?? "", modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if editor.isEditable, editor.isFocused, let command = NoteStyleItems.command(for: event) { editor.perform(command); return true }
        switch (key, modifiers) {
        case ("w", .command): close()
        case ("n", .command): controller.newNote()
        case ("f", .command): editor.showFind()
        case ("g", .command): editor.page.find(.nextMatch)
        case ("g", [.command, .shift]): editor.page.find(.previousMatch)
        case ("=", .command), ("=", [.command, .shift]), ("+", .command): if NoteZoom.canStep(1) { NoteZoom.step(1) }
        case ("-", .command): if NoteZoom.canStep(-1) { NoteZoom.step(-1) }
        case ("0", .command): NoteZoom.set(NoteZoom.normal)
        // Editing, and the app's own: ⌘Q, ⌘H, ⌘comma, ⌘`, and ⌃⌘Space for emoji.
        case ("a", .command), ("c", .command), ("v", .command), ("v", [.command, .option, .shift]), ("x", .command), ("z", .command), ("z", [.command, .shift]),
             ("q", .command), ("h", .command), ("h", [.command, .option]), (",", .command), ("`", .command), ("`", [.command, .shift]), (" ", [.command, .control]):
            return super.performKeyEquivalent(with: event)
        default:
            if !super.performKeyEquivalent(with: event) { firstResponder?.keyDown(with: event) }
        }
        return true
    }

    override func becomeKey() {
        super.becomeKey()
        controller?.keyChanged(true)
    }

    override func resignKey() {
        super.resignKey()
        controller?.keyChanged(false)
    }
}

private struct QuickNoteView: View {
    let controller: QuickNoteController
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            Palette.pane.ignoresSafeArea()
            if let model = controller.model, let editor = model.noteEditor {
                NotePane(editor: editor, showsHistory: Binding(get: { model.showsNoteHistory }, set: { model.showsNoteHistory = $0 }))
                    .id(ObjectIdentifier(model))
                    .environment(model.library)
                    .toolbar {
                        ToolbarSpacer(.flexible)
                        ToolbarItemGroup(placement: .primaryAction) { NoteFormatButtons(editor: editor) }
                        ToolbarSpacer(.fixed)
                        ToolbarItemGroup(placement: .primaryAction) {
                            Button("New Quick Note", systemImage: "square.and.pencil") { controller.newNote() }.help("New Quick Note (⌘N)")
                            Button("Open in Window", systemImage: "arrow.up.forward.app") { controller.openInWindow() }.help("Open in a Window")
                        }
                    }
                    .onChange(of: model.library.snapshot.note(editor.id) == nil) { controller.leaveIfGone() }
            }
        }
        .onChange(of: app.library.map(ObjectIdentifier.init)) { controller.leaveIfGone() }
    }
}
