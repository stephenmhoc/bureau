import BureauKit
import SwiftUI

extension FocusedValues {
    /// The key window's screen, for the menu bar and keyboard shortcuts.
    @Entry var screen: ScreenModel?
}

/// The iPad's menu bar and hardware keyboard shortcuts: the Mac's, wherever they make sense.
struct BureauCommands: Commands {
    @FocusedValue(\.screen) private var screen

    private var canAct: Bool { screen.map { !$0.targets.isEmpty } ?? false }
    /// A new to-do has a date and tags too, but isn't there yet to complete or move about.
    private var canEdit: Bool { canAct || screen?.draft != nil }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New To-Do") { screen?.newTodo() }
                .keyboardShortcut("n")
                .disabled(screen == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find") { screen?.isSearching = true }
                .keyboardShortcut("f")
                .disabled(screen == nil)
        }
        CommandMenu("Items") {
            Group {
                Button("When…") { screen?.edit(.when) }.keyboardShortcut("s")
                Button("Move…") { screen?.edit(.move) }.keyboardShortcut("m", modifiers: [.command, .shift])
                Button("Tags…") { screen?.edit(.tags) }.keyboardShortcut("t", modifiers: [.command, .shift])
                Button("Deadline…") { screen?.edit(.deadline) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Repeat…") { screen?.edit(.repeatRule) }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
            .disabled(!canEdit)
            Divider()
            Group {
                Button("Today") { act { $0.setWhen($1, .day($0.library.today)) } }.keyboardShortcut("t")
                Button("This Evening") { act { $0.setWhen($1, .day($0.library.today, evening: true)) } }.keyboardShortcut("e")
                Button("Someday") { act { $0.setWhen($1, .someday) } }.keyboardShortcut("o")
                Button("Clear Date") { act { $0.setWhen($1, nil) } }.keyboardShortcut("r")
                Divider()
                Button("Mark as Completed") { act { $0.complete($1) } }.keyboardShortcut("k")
                Button("Mark as Canceled") { act { $0.complete($1, canceled: true) } }.keyboardShortcut("k", modifiers: [.command, .option])
                Button("Duplicate To-Do") { act { $0.duplicate($1) } }.keyboardShortcut("d")
            }
            .disabled(!canAct)
            // While typing, it deletes back to the start of the line.
            Button("Delete To-Do") { act { $0.delete($1) } }
                .keyboardShortcut(.delete)
                .disabled(!canAct || screen?.isEditing ?? true)
            Divider()
            Button("Log Completed") { if let screen { ScreenModel.animated { screen.session.logCompleted() } } }
                .keyboardShortcut("y", modifiers: [.command, .shift])
                .disabled(screen == nil)
        }
        CommandMenu("Go") {
            ForEach(Array([ListID.inbox, .today, .upcoming, .anytime, .someday, .logbook].enumerated()), id: \.element) { i, list in
                Button(list.title(in: LibrarySnapshot())) { screen?.go(to: list) }
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            .disabled(screen == nil)
        }
    }

    private func act(_ body: (ScreenModel, [UUID]) -> Void) {
        if let screen { body(screen, screen.targets) }
    }
}
