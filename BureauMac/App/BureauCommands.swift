import BureauKit
import SwiftUI

/// The menus, in Things' shortcuts. Each item acts on the key window and is disabled when it doesn't apply.
/// Making to-dos and going to lists work without a main window in front, by bringing one forward or opening one.
struct BureauCommands: Commands {
    let app: AppModel
    let quickNote: QuickNoteController
    @FocusedValue(\.windowModel) private var focusedModel
    @FocusedValue(\.quickFind) private var focusedQuickFind
    @FocusedValue(\.noteHost) private var focusedNoteHost
    @Environment(\.openWindow) private var openWindow

    // While Quick Note has the keyboard, nothing here is for the window behind it.
    private var model: WindowModel? { quickNote.host == nil ? focusedModel : nil }
    private var quickFind: QuickFind? { quickNote.host == nil ? focusedQuickFind : nil }
    private var noteHost: NoteHostBox? { quickNote.host ?? focusedNoteHost }

    var body: some Commands {
        SidebarCommands()
        ToolbarCommands()

        CommandGroup(replacing: .newItem) {
            Button("New To-Do") { run { $0.newTodo() } }
                .keyboardShortcut(showsNotes ? nil : KeyboardShortcut("n"))
                .disabled(!(model?.canCreateTodo ?? canOpen))
            // ⌘N where notes are showing, as in Apple Notes.
            Button("New Note") { if quickNote.host != nil { quickNote.newNote() } else { run { $0.newNote() } } }
                .keyboardShortcut(showsNotes ? KeyboardShortcut("n") : KeyboardShortcut("n", modifiers: [.command, .option, .control]))
                .disabled(!canOpen)
            Button("New Repeating To-Do") { model?.newRepeatingTodo() }
                .disabled(!(model?.canCreateTodo ?? false))
            Button("New Heading") { model?.newHeading() }
                .keyboardShortcut(showsNotes ? nil : KeyboardShortcut("n", modifiers: [.command, .shift]))
                .disabled(!(model?.canAddHeading ?? false))
            Button("New Heading with Selection") { model?.newHeadingWithSelection() }
                .keyboardShortcut("n", modifiers: [.command, .option, .shift])
                .disabled(!(model?.canAddHeadingWithSelection ?? false))
            Button("New Project") { run { $0.newProject() } }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!canOpen)
            Button("New Folder") { run { $0.newFolder() } }
                .disabled(!canOpen)
            Button("New Area") { run { $0.newArea() } }
                .disabled(!canOpen)
            Divider()
            Button("New Bureau Window") { openWindow(id: MainWindow.sceneID) }
                .keyboardShortcut("n", modifiers: [.command, .control])
            Button("Open Note in New Window") { for id in notes { openWindow(id: NoteWindow.sceneID, value: id) } }
                .disabled(notes.isEmpty || model == nil)
        }

        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") { PrintList.pageSetup(window: NSApp.keyWindow) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Print…") { print() }
                .keyboardShortcut("p")
                .disabled(noteHost?.host.shownEditor == nil && (model == nil || (model?.list.isNotes == true && model?.isSearching != true)))
        }

        // In the app menu after Settings, as Things has it. Holding Option, as in the Finder, it doesn't ask first.
        CommandGroup(after: .appSettings) {
            Button("Empty Trash…") { run { $0.askToEmptyTrash() } }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled((app.library?.trashCount ?? 0) == 0)
                .modifierKeyAlternate(.option) {
                    Button("Empty Trash") { model?.emptyTrashWithoutAsking() }
                        .disabled(!(model?.canEmptyTrash ?? false))
                }
        }

        CommandGroup(after: .pasteboard) {
            Button("Move Here") { model?.moveCopiedTodosHere() }
                .keyboardShortcut("v", modifiers: [.command, .option])
                .disabled(!(model?.canMoveHere ?? false) || (model?.isEditing ?? true))
            Divider()
            Button("Duplicate To-Do") { model?.duplicate() }
                .keyboardShortcut("d")
                .disabled(!canAct)
            if model?.list == .trash {
                Button("Delete Immediately…") { model.map { $0.askToDeleteImmediately(Array($0.selection)) } }
                    .keyboardShortcut(.delete)
                    .disabled((model?.selection.isEmpty ?? true) || (model?.isEditing ?? true))
            } else if !notes.isEmpty {
                Button(notes.count == 1 ? "Delete Note" : "Delete Notes") { deleteNotes() }
                    .keyboardShortcut(isWriting ? nil : KeyboardShortcut(.delete))
            } else {
                Button("Delete To-Do") { model?.delete() }
                    .keyboardShortcut(.delete)
                    .disabled(!canAct || (model?.isEditing ?? true))
            }
        }

        CommandGroup(after: .textEditing) {
            // While a note is being read or written, ⌘F looks in it.
            if let editor = noteHost?.host.shownEditor, editor.isFocused || editor.isFinding || quickFind == nil {
                Button("Find in Note…") { editor.showFind() }.keyboardShortcut("f")
                FindAgainItems(editor: editor)
                Button("Quick Find") { quickFind?.show() }.disabled(quickFind == nil)
            } else {
                Button("Quick Find") { quickFind?.show() }
                    .keyboardShortcut("f")
                    .disabled(quickFind == nil)
                // From the list too, such as after opening what a search found.
                FindAgainItems(editor: noteHost?.host.shownEditor)
            }
            Button("Search") { run { $0.searchPresented = true } }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!canOpen)
        }

        CommandMenu("Items") {
            Button("When…") { model?.show(.when) }
                .keyboardShortcut("s")
                .disabled(!canAct)
            Button("Move…") { if notes.isEmpty { model?.show(.move) } else { noteHost?.host.moveNotes() } }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!canAct && (noteHost?.host.pinnable.isEmpty ?? true))
            Button("Tags…") { if notes.isEmpty { model?.show(.tags) } else { noteHost?.host.tagNotes() } }
                .keyboardShortcut(isWriting ? nil : KeyboardShortcut("t", modifiers: [.command, .shift]))
                .disabled(!canAct && (noteHost?.host.pinnable.isEmpty ?? true))
            Button("Deadline…") { model?.show(.deadline) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!canAct)
            Button("Repeat…") { model?.show(.repeatRule) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!canAct)
            Button("Add Checklist") { model?.addChecklistItem() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!canAct || (model?.targets.count ?? 0) != 1)
            Divider()
            if let host = noteHost?.host, !notes.isEmpty {
                Button(!host.pinnable.isEmpty && host.pinnable.allSatisfy(\.pinned) ? "Unpin Note" : "Pin Note") { host.togglePinned() }
                    .disabled(host.pinnable.isEmpty)
                Button("Link To-Do…") { host.shownEditor?.isLinking = true }.disabled(host.shownEditor?.isEditable != true)
                Button("New To-Do from Selection") { host.shownEditor?.newTodoFromSelection() }.disabled(host.shownEditor?.hasSelection != true)
            } else {
                Button("Link to Note…") { model?.show(.linkNote) }.disabled(!canAct || (model?.targets.count ?? 0) != 1)
            }
            Divider()
            Menu("Give to") { GiveToItemsMenu(model: model) }
                .disabled(model?.givableTodos.isEmpty ?? true)
            Button("Take Back") { model?.give(to: nil) }
                .disabled(!(model?.canTakeBack ?? false))
            Button("Send Back…") { if let model, let done = model.finishedTodo { model.beginSendingBack(done.id) } }
                .disabled(model?.finishedTodo == nil)
            Divider()
            Menu("Complete") {
                Button(allDone ? "Mark as Open" : "Mark as Completed") { model?.complete() }
                    .keyboardShortcut(isWriting ? nil : KeyboardShortcut("k"))
                    .disabled(!canAct)
                Button("Mark as Canceled") { model?.complete(canceled: true) }
                    .keyboardShortcut("k", modifiers: [.command, .option])
                    .disabled(!canAct)
            }
            Menu("Shortcuts") {
                Button("When…") { model?.show(.when) }
                    .disabled(!canAct)
                Button("Today") { model?.setWhen(.day(Day.today())) }
                    .keyboardShortcut("t")
                    .disabled(!canAct)
                Button("This Evening") { model?.setWhen(.day(Day.today(), evening: true)) }
                    .keyboardShortcut("e")
                    .disabled(!canAct)
                Button("Clear") { model?.setWhen(nil) }
                    .keyboardShortcut("r")
                    .disabled(!canAct)
                let isFocus = model?.targetsAreFocus ?? false
                Button(isFocus ? "Remove from Focus" : "Focus") { model?.setFocus(!isFocus) }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                    .disabled(!canAct || !(model?.hasOpenTarget ?? false))
                Divider()
                Button("Start a Day Later") { model?.shiftWhen(by: 1) }
                    .keyboardShortcut("]", modifiers: .control)
                    .disabled(!canAct)
                Button("Start a Day Earlier") { model?.shiftWhen(by: -1) }
                    .keyboardShortcut("[", modifiers: .control)
                    .disabled(!canAct)
            }
            Divider()
            // No shortcut, as in Things, where ⌘I is italic in notes.
            Button("Get Info") { model?.getInfo() }
                .disabled(!canAct || (model?.isEditing ?? true))
            if let host = noteHost?.host, host.shownEditor != nil {
                Button(host.showsNoteHistory ? "Hide History" : "Show History") { host.showsNoteHistory.toggle() }
            } else {
                Button("History…") { model?.showHistory() }
                    .disabled(model?.historyRecord == nil)
            }
            Button("Convert to Project…") { model?.convertToProject() }
                .disabled(!(model?.canConvertToProject ?? false))
            Button("Remove From Project/Area") { model?.removeFromList() }
                .disabled(!(model?.canRemoveFromList ?? false))
            Button("Show in Area") { model?.showInList() }
                .keyboardShortcut("l")
                .disabled(model?.showInListTarget == nil)
            Button("Log Completed") { model?.logCompleted() }
                .keyboardShortcut("y", modifiers: [.command, .shift])
                .disabled(model == nil || model?.list == .logbook || model?.list == .trash || model?.showsNotes == true)
            Divider()
            Button("Move Up") { model?.moveSelection(up: true) }
                .keyboardShortcut(.upArrow)
                .disabled(!canReorder)
            Button("Move Down") { model?.moveSelection(up: false) }
                .keyboardShortcut(.downArrow)
                .disabled(!canReorder)
        }

        // Things has no Go menu: its lists are under View › Go To.
        CommandGroup(before: .sidebar) {
            Button(model?.session.showsRest == true ? "Hide the Rest of Today" : "Show the Rest of Today") { model?.toggleRest() }
                .keyboardShortcut("r", modifiers: [.command, .control])
                .disabled(model?.isSearching == true || model?.noteEditor != nil || model?.list != .today || model?.content.rest == nil)
            Menu("Go To") {
                ForEach(Array(ListID.builtIn.enumerated()), id: \.offset) { i, id in
                    let button = Button(id.title(in: LibrarySnapshot())) { run { $0.go(to: id) } }.disabled(!canOpen || model.map { !id.exists(in: $0.library) } == true)
                    if i < 5 {
                        button.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                    } else {
                        button
                    }
                }
                Divider()
                ForEach([ListID.notes, .handwritten, .journal], id: \.self) { id in
                    let button = Button(id.title(in: LibrarySnapshot())) { run { $0.go(to: id) } }.disabled(!canOpen)
                    if id == .notes { button.keyboardShortcut("6") } else { button }
                }
                Divider()
                // Lists Things has only here, not in the sidebar; no shortcuts, as in Things.
                ForEach(ListID.goToOnly, id: \.self) { id in
                    Button(id.title(in: LibrarySnapshot())) { run { $0.go(to: id) } }.disabled(!canOpen)
                }
            }
            Button("Reset Sidebar Order") { SidebarOrder.shared.reset(undo: model?.undo) }
                .disabled(SidebarOrder.shared.arrangement == .init())
            Divider()
        }

        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { openWindow(id: ShortcutsWindow.id) }
                .keyboardShortcut("/", modifiers: [.command, .shift])
        }
    }

    /// Whether there's a window, or a library to open one on.
    private var canOpen: Bool { model != nil || app.library != nil }

    private func run(_ command: @escaping (WindowModel) -> Void) {
        if let model { command(model) } else { app.run(command) { openWindow(id: MainWindow.sceneID) } }
    }

    /// The notes a command acts on, in either kind of window.
    private var notes: [UUID] { noteHost?.host.noteTargets ?? [] }
    private var showsNotes: Bool { model?.showsNotes ?? (noteHost != nil) }
    /// A note's text has the keyboard, and with it the shortcuts notes and to-dos both use.
    private var isWriting: Bool { noteHost?.host.shownEditor.map { $0.isFocused && $0.isEditable } ?? false }

    /// ⌘⌫ in the title, the find bar or a search field is that field's own: it clears back to the start of the line.
    private func deleteNotes() {
        if NSApp.currentEvent?.type == .keyDown, let field = NSApp.keyWindow?.firstResponder as? NSText, field.isEditable {
            field.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:)))
        } else {
            noteHost?.host.deleteNotes(notes)
        }
    }

    /// The note showing, or else the list.
    private func print() {
        if let editor = noteHost?.host.shownEditor {
            editor.flush()
            if let note = editor.note { NotePrint.print(note, app: app, window: NSApp.keyWindow) }
        } else if let model {
            PrintList.print(model, window: NSApp.keyWindow)
        }
    }

    private var canAct: Bool { (model?.hasTargets ?? false) && model?.list != .trash }

    private var canReorder: Bool {
        guard let model, !model.isEditing, model.hasTargets else { return false }
        return model.canReorder
    }

    private var allDone: Bool {
        guard let model, model.hasTargets else { return false }
        return model.targets.compactMap(model.library.snapshot.todo).allSatisfy(\.isDone)
    }
}

private struct GiveToItemsMenu: View {
    let model: WindowModel?

    var body: some View {
        if let model { GiveToItems(todos: model.givableTodos, library: model.library) { model.give(to: $0) } }
    }
}

/// ⌘G and ⇧⌘G in the note showing, whether or not its text has the keyboard.
private struct FindAgainItems: View {
    let editor: NoteEditor?

    private func again(_ action: NSTextFinder.Action) {
        editor?.showText()
        editor?.page.find(action)
    }

    var body: some View {
        Button("Find Next") { again(.nextMatch) }.keyboardShortcut("g").disabled(editor == nil)
        Button("Find Previous") { again(.previousMatch) }.keyboardShortcut("g", modifiers: [.command, .shift]).disabled(editor == nil)
    }
}
