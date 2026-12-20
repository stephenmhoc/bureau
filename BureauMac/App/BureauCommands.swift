import BureauKit
import SwiftUI

/// The menus, in Things' shortcuts. Each item acts on the key window and is disabled when it doesn't apply.
struct BureauCommands: Commands {
    @FocusedValue(\.windowModel) private var model
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        SidebarCommands()
        ToolbarCommands()

        CommandGroup(replacing: .newItem) {
            Button("New To-Do") { model?.newTodo() }
                .keyboardShortcut("n")
                .disabled(!(model?.canCreateTodo ?? false))
            Button("New Heading") { model?.newHeading() }
                .keyboardShortcut("n", modifiers: [.command, .shift])
                .disabled(!(model?.canAddHeading ?? false))
            Button("New Project") { model?.newProject() }
                .keyboardShortcut("n", modifiers: [.command, .option])
                .disabled(model == nil)
            Button("New Area") { model?.newArea() }
                .disabled(model == nil)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Duplicate To-Do") { model?.duplicate() }
                .keyboardShortcut("d")
                .disabled(!canAct)
            Button("Delete To-Do") { model?.delete() }
                .keyboardShortcut(.delete)
                .disabled(!canAct || (model?.isEditing ?? true) || model?.list == .trash)
        }

        CommandGroup(after: .textEditing) {
            Button("Find") { model?.searchPresented = true }
                .keyboardShortcut("f")
                .disabled(model == nil)
        }

        CommandMenu("Items") {
            Button(allDone ? "Mark as Open" : "Complete") { model?.complete() }
                .keyboardShortcut("k")
                .disabled(!canAct)
            Button("Cancel") { model?.complete(canceled: true) }
                .keyboardShortcut("k", modifiers: [.command, .option])
                .disabled(!canAct)
            Divider()
            Button("When…") { model?.show(.when) }
                .keyboardShortcut("s")
                .disabled(!canAct)
            Button("Start Today") { model?.setWhen(.day(Day.today())) }
                .keyboardShortcut("t")
                .disabled(!canAct)
            Button("Start This Evening") { model?.setWhen(.day(Day.today(), evening: true)) }
                .keyboardShortcut("e")
                .disabled(!canAct)
            Button("Start Anytime") { model?.setWhen(nil) }
                .keyboardShortcut("r")
                .disabled(!canAct)
            Button("Start Someday") { model?.setWhen(.someday) }
                .keyboardShortcut("o")
                .disabled(!canAct)
            Button("Start a Day Later") { model?.shiftWhen(by: 1) }
                .keyboardShortcut("]", modifiers: .control)
                .disabled(!canAct)
            Button("Start a Day Earlier") { model?.shiftWhen(by: -1) }
                .keyboardShortcut("[", modifiers: .control)
                .disabled(!canAct)
            Divider()
            Button("Deadline…") { model?.show(.deadline) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
                .disabled(!canAct)
            Button("Tags…") { model?.request(.tags) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(!canAct)
            Button("Add Checklist") { model?.request(.checklist) }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!canAct || (model?.targets.count ?? 0) != 1)
            Button("Repeat…") { model?.show(.repeatRule) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(!canAct)
            Button("Move…") { model?.show(.move) }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(!canAct)
            Divider()
            Button("Move Up") { model?.moveSelection(up: true) }
                .keyboardShortcut(.upArrow)
                .disabled(!canReorder)
            Button("Move Down") { model?.moveSelection(up: false) }
                .keyboardShortcut(.downArrow)
                .disabled(!canReorder)
        }

        CommandMenu("Go") {
            ForEach(Array(ListID.builtIn.enumerated()), id: \.offset) { i, id in
                let button = Button(id.title(in: LibrarySnapshot())) { model?.go(to: id) }.disabled(model == nil)
                if i < 6 {
                    button.keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
                } else {
                    button
                }
            }
        }

        CommandGroup(replacing: .help) {
            Button("Keyboard Shortcuts") { openWindow(id: ShortcutsWindow.id) }
                .keyboardShortcut("/", modifiers: [.command, .shift])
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
