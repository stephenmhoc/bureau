import BureauKit
import SwiftUI

/// The menus, in Things' shortcuts. Each item acts on the key window and is disabled when it doesn't apply.
/// Making to-dos and going to lists work without a main window in front, by bringing one forward or opening one.
struct BureauCommands: Commands {
    let app: AppModel
    @FocusedValue(\.windowModel) private var model
    @FocusedValue(\.quickFind) private var quickFind
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()
        ToolbarCommands()

        CommandGroup(replacing: .newItem) {
            Button("New To-Do") { run { $0.newTodo() } }
                .keyboardShortcut("n")
                .disabled(!(model?.canCreateTodo ?? canOpen))
            Button("New Repeating To-Do") { model?.newRepeatingTodo() }
                .disabled(!(model?.canCreateTodo ?? false))
            Button("New Heading") { model?.newHeading() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!(model?.canAddHeading ?? false))
            Button("New Heading with Selection") { model?.newHeadingWithSelection() }
                .keyboardShortcut("n", modifiers: [.command, .option, .shift])
                .disabled(!(model?.canAddHeadingWithSelection ?? false))
            Button("New Project") { run { $0.newProject() } }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(!canOpen)
            Button("New Area") { run { $0.newArea() } }
                .disabled(!canOpen)
            Divider()
            Button("New Bureau Window") { openWindow(id: MainWindow.sceneID) }
                .keyboardShortcut("n", modifiers: [.command, .control])
        }

        CommandGroup(replacing: .printItem) {
            Button("Page Setup…") { PrintList.pageSetup(window: NSApp.keyWindow) }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Print…") { model.map { PrintList.print($0, window: NSApp.keyWindow) } }
                .keyboardShortcut("p")
                .disabled(model == nil)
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
            } else {
                Button("Delete To-Do") { model?.delete() }
                    .keyboardShortcut(.delete)
                    .disabled(!canAct || (model?.isEditing ?? true))
            }
        }

        CommandGroup(after: .textEditing) {
            Button("Quick Find") { quickFind?.show() }
                .keyboardShortcut("f")
                .disabled(quickFind == nil)
            Button("Search") { run { $0.searchPresented = true } }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(!canOpen)
        }

        CommandMenu("Items") {
            Button("When…") { model?.show(.when) }
                .keyboardShortcut("s")
                .disabled(!canAct)
            Button("Move…") { model?.show(.move) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!canAct)
            Button("Tags…") { model?.show(.tags) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!canAct)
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
            Menu("Complete") {
                Button(allDone ? "Mark as Open" : "Mark as Completed") { model?.complete() }
                    .keyboardShortcut("k")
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
                Button("Someday") { model?.setWhen(.someday) }
                    .keyboardShortcut("o")
                    .disabled(!canAct)
                Button("Clear") { model?.setWhen(nil) }
                    .keyboardShortcut("r")
                    .disabled(!canAct)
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
            Button("History…") { model?.showHistory() }
                .disabled(model?.historyRecord == nil)
            Button("Convert to Project…") { model?.convertToProject() }
                .disabled(!(model?.canConvertToProject ?? false))
            Button("Remove From Project/Area") { model?.removeFromList() }
                .disabled(!(model?.canRemoveFromList ?? false))
            Button("Show in Area") { model?.showInList() }
                .keyboardShortcut("l")
                .disabled(model?.showInListTarget == nil)
            Button("Log Completed") { model?.logCompleted() }
                .keyboardShortcut("y", modifiers: [.command, .shift])
                .disabled(model == nil || model?.list == .logbook || model?.list == .trash)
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
            Menu("Go To") {
                ForEach(Array(ListID.builtIn.enumerated()), id: \.offset) { i, id in
                    let button = Button(id.title(in: LibrarySnapshot())) { run { $0.go(to: id) } }.disabled(!canOpen)
                    if i < 6 {
                        button.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                    } else {
                        button
                    }
                }
                Divider()
                // Lists Things has only here, not in the sidebar; no shortcuts, as in Things.
                ForEach(ListID.goToOnly, id: \.self) { id in
                    Button(id.title(in: LibrarySnapshot())) { run { $0.go(to: id) } }.disabled(!canOpen)
                }
            }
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
