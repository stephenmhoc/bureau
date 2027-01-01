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

    /// ⌘N makes what I'm looking at, and ⇧⌘N the other.
    private var isInNotes: Bool { screen.map { $0.note != nil || $0.shown?.isNotes ?? false } ?? false }
    private var editor: NoteEditor? { screen?.note.flatMap { $0.isInText ? $0 : nil } }

    /// The open handwritten note.
    private var page: NoteEditor? { screen?.note.flatMap { $0.isHandwritten ? $0 : nil } }

    /// The open note, unless it's the journal's.
    private var taggable: UUID? { screen?.note.flatMap { $0.isReadOnly ? nil : $0.id } }

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New To-Do") { screen?.newTodo() }
                .keyboardShortcut("n", modifiers: isInNotes ? [.command, .shift] : .command)
                .disabled(screen == nil)
            Button("New Note") { screen?.newNote() }
                .keyboardShortcut("n", modifiers: isInNotes ? .command : [.command, .shift])
                .disabled(screen == nil)
        }
        CommandMenu("Format") {
            Group {
                Button("Title") { editor?.format(.block(.title)) }.keyboardShortcut(editor == nil ? nil : KeyboardShortcut("t", modifiers: [.command, .shift]))
                Button("Heading") { editor?.format(.block(.heading)) }.keyboardShortcut("h", modifiers: [.command, .shift])
                Button("Subheading") { editor?.format(.block(.subheading)) }.keyboardShortcut("j", modifiers: [.command, .shift])
                Button("Body") { editor?.format(.block(.body)) }.keyboardShortcut("b", modifiers: [.command, .shift])
                Divider()
                Button("Checklist") { editor?.format(.block(.check)) }.keyboardShortcut("l", modifiers: [.command, .shift])
                Button("Bulleted List") { editor?.format(.block(.bullet)) }.keyboardShortcut("7", modifiers: [.command, .shift])
                Button("Numbered List") { editor?.format(.block(.number)) }.keyboardShortcut("9", modifiers: [.command, .shift])
                Button("Quote") { editor?.format(.block(.quote)) }.keyboardShortcut("'")
                Divider()
                Button("Bold") { editor?.format(.wrap("**")) }.keyboardShortcut("b")
                Button("Italic") { editor?.format(.wrap("*")) }.keyboardShortcut("i")
                Button("Strikethrough") { editor?.format(.wrap("~~")) }.keyboardShortcut("x", modifiers: [.command, .shift])
                Button("Code") { editor?.format(.wrap("`")) }
                Button("Add Link…") { editor?.format(.link) }.keyboardShortcut(editor == nil ? nil : KeyboardShortcut("k"))
                Divider()
                Button("Insert Table") { editor?.format(.table) }.keyboardShortcut("t", modifiers: [.command, .option])
                TableItems(editor: editor)
                Divider()
                Button("Indent") { editor?.format(.indent(1)) }.keyboardShortcut("]")
                Button("Outdent") { editor?.format(.indent(-1)) }.keyboardShortcut("[")
            }
            .disabled(editor == nil)
            Divider()
            Group {
                Button("Check Item") { editor?.format(.tick) }.keyboardShortcut("u", modifiers: [.command, .shift])
                Menu("Checklist Items") {
                    Button("Check All") { editor?.format(.tickAll(true)) }
                    Button("Uncheck All") { editor?.format(.tickAll(false)) }
                    Button("Move Checked to Bottom") { editor?.format(.moveTicked) }
                }
                Button("Move Up") { editor?.format(.move(up: true)) }.keyboardShortcut(.upArrow, modifiers: [.command, .control])
                Button("Move Down") { editor?.format(.move(up: false)) }.keyboardShortcut(.downArrow, modifiers: [.command, .control])
            }
            .disabled(editor == nil)
        }
        CommandGroup(after: .textEditing) {
            Button("Find") { if let screen { if let note = screen.note { note.find() } else { screen.isSearching = true } } }
                .keyboardShortcut("f")
                .disabled(screen == nil)
        }
        CommandGroup(before: .toolbar) {
            ForEach(Array(PageMode.allCases.enumerated()), id: \.element) { i, shows in
                Toggle(shows.command, isOn: Binding(get: { page?.shows == shows }, set: { _ in page?.show(shows) }))
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")), modifiers: [.command, .option])
            }
            .disabled(page == nil)
            Button("Open Page") { page?.openPage() }.keyboardShortcut("y").disabled(page == nil || page?.shows == .text)
            Divider()
        }
        CommandMenu("Items") {
            Group {
                Button("When…") { screen?.edit(.when) }.keyboardShortcut("s")
                Button("Move…") { screen?.edit(.move) }.keyboardShortcut("m", modifiers: [.command, .shift])
            }
            .disabled(!canEdit)
            // While writing it's Title, as in the Format menu.
            Button("Tags…") { if let screen { if let taggable { screen.editTags(ofNotes: [taggable]) } else { screen.edit(.tags) } } }
                .keyboardShortcut(editor == nil ? KeyboardShortcut("t", modifiers: [.command, .shift]) : nil)
                .disabled(!canEdit && taggable == nil)
            Group {
                Button("Deadline…") { screen?.edit(.deadline) }.keyboardShortcut("d", modifiers: [.command, .shift])
                Button("Repeat…") { screen?.edit(.repeatRule) }.keyboardShortcut("r", modifiers: [.command, .shift])
            }
            .disabled(!canEdit)
            Divider()
            Group {
                Button("Today") { act { $0.setWhen($1, .day($0.library.today)) } }.keyboardShortcut("t")
                Button("This Evening") { act { $0.setWhen($1, .day($0.library.today, evening: true)) } }.keyboardShortcut("e")
                Button("Clear Date") { act { $0.setWhen($1, nil) } }.keyboardShortcut("r")
                Divider()
                Button("Mark as Completed") { act { $0.complete($1) } }.keyboardShortcut(editor == nil ? KeyboardShortcut("k") : nil)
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
        CommandGroup(before: .sidebar) {
            Button(screen?.session.showsRest == true ? "Hide the Rest of Today" : "Show the Rest of Today") { screen?.toggleRest() }
                .keyboardShortcut("r", modifiers: [.command, .control])
                .disabled(screen?.shown != .today || screen?.isSearching == true || screen?.note != nil || screen?.content.rest == nil)
        }
        CommandMenu("Go") {
            ForEach(Array([ListID.inbox, .today, .upcoming, .anytime, .logbook, .notes].enumerated()), id: \.element) { i, list in
                Button(list.title(in: LibrarySnapshot())) { screen?.go(to: list) }
                    .disabled(screen.map { !list.exists(in: $0.library) } ?? true)
                    .keyboardShortcut(KeyEquivalent(Character("\(i + 1)")))
            }
            .disabled(screen == nil)
        }
    }

    private func act(_ body: (ScreenModel, [UUID]) -> Void) {
        if let screen { body(screen, screen.targets) }
    }
}

/// What can be done to the table being written in.
private struct TableItems: View {
    let editor: NoteEditor?

    var body: some View {
        Menu("Table") {
            ForEach(NoteTableCommand.row + NoteTableCommand.column + [NoteTableCommand.align] + NoteTableCommand.table, id: \.self) { group in
                Section { ForEach(group, id: \.self) { command in Button(command.alignment == nil ? command.title : "Align \(command.title)") { editor?.tables.perform(command) } } }
            }
        }
        .disabled(editor?.isInCell != true)
    }
}
