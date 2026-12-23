import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// A note in a window of its own.
struct NoteWindow: View {
    static let sceneID = "note"

    let id: UUID?
    @Environment(Library.self) private var library
    @Environment(AppModel.self) private var app
    @Environment(\.undoManager) private var undoManager
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss
    @State private var model: NoteWindowModel?
    @State private var width: CGFloat = 0

    var body: some View {
        Group {
            if let editor = model?.noteEditor {
                NotePane(editor: editor, showsHistory: Binding(get: { model?.showsNoteHistory ?? false }, set: { model?.showsNoteHistory = $0 }))
                    .navigationTitle(library.snapshot.note(editor.id)?.displayTitle ?? "Note")
                    .toolbar {
                        ToolbarSpacer(.flexible)
                        if editor.isEditable {
                            ToolbarItemGroup(placement: .primaryAction) { NoteFormatButtons(editor: editor) }
                            ToolbarSpacer(.fixed)
                        }
                        if library.snapshot.note(editor.id)?.page != nil {
                            ToolbarItem(placement: .primaryAction) { NotePageModePicker(editor: editor, room: width) }
                            ToolbarSpacer(.fixed)
                        }
                        ToolbarItemGroup(placement: .primaryAction) { if let model { NoteHistoryButton(host: model) } }
                        if editor.isEditable {
                            ToolbarSpacer(.fixed)
                            ToolbarItemGroup(placement: .primaryAction) {
                                NoteShareButton(editor: editor)
                                PublishButton(editor: editor)
                            }
                        }
                    }
            } else {
                ContentUnavailableView("This Note Is Gone", systemImage: "note.text", description: Text("It was deleted."))
                    .background(Palette.pane)
            }
        }
        .toolbar(removing: .title)
        .modifier(NightWindow(isNight: model?.noteEditor?.isNight == true))
        .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        .frame(minWidth: 380, minHeight: 300)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .focusedSceneValue(\.noteHost, model.map(NoteHostBox.init))
        .onAppear(perform: open)
        .onDisappear { model?.close() }
        .onChange(of: undoManager) { _, new in model?.undo = new }
        .onChange(of: model.map { m in m.noteEditor.map { library.snapshot.note($0.id) == nil } ?? false }) { _, gone in
            guard gone == true, let model, model.leaveIfGone() else { return }
            dismiss()
        }
    }

    private func open() {
        guard model?.noteEditor == nil, let id, let session = library.noteSession(id) else { return }
        let m = NoteWindowModel(NoteEditor(session, in: library, app: app), in: library, app: app)
        m.undo = undoManager
        // To-dos and lists are shown in the main window.
        m.noteEditor?.onOpenTodo = { todo in app.run({ $0.reveal(todo) }) { openWindow(id: MainWindow.sceneID) } }
        m.noteEditor?.onOpenList = { list in app.run({ $0.go(to: list) }) { openWindow(id: MainWindow.sceneID) } }
        m.noteEditor?.followsLinks { command in app.run(command) { openWindow(id: MainWindow.sceneID) } }
        m.noteEditor?.onShowHistory = { [weak m] in m?.showsNoteHistory = true }
        m.noteEditor?.undoManager = { [weak m] in m?.undo }
        model = m
        m.noteEditor?.focus()
    }
}

@Observable
final class NoteWindowModel: NoteHost {
    let library: Library
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored var undo: UndoManager? { didSet { UndoTimes.follow(undo) } }
    private(set) var noteEditor: NoteEditor?
    var showsNoteHistory = false
    var noteTargets: [UUID] { noteEditor.map { [$0.id] } ?? [] }

    init(_ editor: NoteEditor, in library: Library, app: AppModel? = nil) {
        (self.library, self.app) = (library, app)
        noteEditor = editor
        editor.session.opened()
        library.markRead(editor.id)
    }

    func close() {
        guard let editor = noteEditor else { return }
        editor.flush()
        editor.session.close()
        noteEditor = nil
    }

    /// Closes a note deleted elsewhere, unless what's typed here brings it back.
    func leaveIfGone() -> Bool {
        guard let editor = noteEditor else { return true }
        editor.flush()
        guard library.snapshot.note(editor.id) == nil else { return false }
        close()
        return true
    }

    func deleteNotes(_ ids: [UUID]) {
        noteEditor?.flush()
        // This window closes, and its undo with it, so it's the main window's to take back.
        library.deleteNotes(ids, undo: app?.frontWindow?.undo ?? undo)
    }

    func moveNotes() { noteEditor?.isMoving = true }
    func tagNotes() { noteEditor?.isTagging = true }
}

/// The key window's notes, for the menus.
struct NoteHostBox: Equatable {
    let host: any NoteHost
    init(_ host: any NoteHost) { self.host = host }
    static func == (a: Self, b: Self) -> Bool { a.host === b.host }
}

extension FocusedValues {
    @Entry var noteHost: NoteHostBox?
}
