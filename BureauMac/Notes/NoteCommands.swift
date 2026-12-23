import AppKit
import BureauKit
import SwiftUI

/// The menus for notes: Format, View › Zoom, and what the File, Edit and Items menus do to notes. Shortcuts follow Apple
/// Notes. Those Things uses for to-dos, such as ⌘K and ⇧⌘T, are the note's only while its text has the keyboard.
struct NoteCommands: Commands {
    @FocusedValue(\.noteHost) private var focused
    /// Read so the items follow the size.
    @AppStorage(NoteZoom.key) private var zoom = Double(NoteZoom.normal)

    private var host: (any NoteHost)? { focused?.host }
    /// The note being written in, or nil.
    private var editor: NoteEditor? { host?.noteEditor.flatMap { $0.isEditable && $0.isFocused ? $0 : nil } }

    private var showsNote: Bool { host?.noteEditor != nil && (host as? WindowModel)?.isSearching != true }

    var body: some Commands {
        let _ = zoom
        CommandMenu("Format") {
            if let editor { NoteStyleItems(editor: editor, shortcuts: true) } else { NoteStyleItems(editor: nil, shortcuts: true).disabled(true) }
        }
        // After Import and Export's place in the File menu.
        CommandGroup(after: .importExport) {
            Button("Insert Image…") { host?.noteEditor?.choose(images: true) }.disabled(!showsNote || host?.noteEditor?.isEditable != true)
            Button("Insert File…") { host?.noteEditor?.choose(images: false) }.disabled(!showsNote || host?.noteEditor?.isEditable != true)
            Button("Publish…") { host?.noteEditor?.publish() }.disabled(!showsNote || host?.noteEditor?.isEditable != true)
        }
        CommandGroup(before: .sidebar) {
            Button("Zoom In") { NoteZoom.step(1) }.keyboardShortcut("+").disabled(!showsNote || !NoteZoom.canStep(1))
            Button("Zoom Out") { NoteZoom.step(-1) }.keyboardShortcut("-").disabled(!showsNote || !NoteZoom.canStep(-1))
            Button("Actual Size") { NoteZoom.set(NoteZoom.normal) }.keyboardShortcut("0").disabled(!showsNote)
            Divider()
        }
    }
}

/// Format's items, for the menu bar and the toolbar's Aa.
struct NoteStyleItems: View {
    let editor: NoteEditor?
    /// The menu bar's have the shortcuts; the same ones twice would confuse the system.
    let shortcuts: Bool

    var body: some View {
        Group {
            block(.title, "t", [.command, .shift])
            block(.heading, "h", [.command, .shift])
            block(.subheading, "j", [.command, .shift])
            block(.body, "b", [.command, .shift])
        }
        .disabled(editor?.cell != nil)
        Divider()
        item("Bold", .bold, "b")
        item("Italic", .italic, "i")
        item("Strikethrough", .strikethrough, "x", [.command, .shift])
        item("Code", .code)
        item("Add Link", .link, "k")
        Divider()
        Group {
            block(.check, "l", [.command, .shift])
            block(.bullet, "7", [.command, .shift])
            block(.number, "9", [.command, .shift])
            block(.quote, "'")
        }
        .disabled(editor?.cell != nil)
        Divider()
        item("Insert Table", .table, "t", [.command, .option])
        NoteTableItems(editor: editor)
        Divider()
        item("Indent", .indent, "]").disabled(editor.map { !$0.isInList } ?? true)
        item("Outdent", .outdent, "[").disabled(editor.map { !$0.isInList } ?? true)
    }

    private func block(_ b: MarkdownEditing.Block, _ key: KeyEquivalent, _ modifiers: EventModifiers = .command) -> some View {
        Toggle(NoteEditor.name(b), isOn: Binding(get: { editor?.block == b }, set: { _ in editor?.perform(.block(b)) }))
            .keyboardShortcut(shortcut(key, modifiers))
    }

    private func item(_ title: String, _ command: NoteEditor.Command, _ key: KeyEquivalent? = nil, _ modifiers: EventModifiers = .command) -> some View {
        Button(title) { editor?.perform(command) }.keyboardShortcut(key.flatMap { shortcut($0, modifiers) })
    }

    /// Only while there's a note to use them on, so they never hide a to-do command's.
    private func shortcut(_ key: KeyEquivalent, _ modifiers: EventModifiers) -> KeyboardShortcut? {
        shortcuts && editor != nil ? KeyboardShortcut(key, modifiers: modifiers) : nil
    }
}

/// What can be done to the table being written in.
struct NoteTableItems: View {
    let editor: NoteEditor?

    var body: some View {
        // Read so the items follow the cell.
        let cell = editor?.cell
        Group {
            Menu("Row") { groups(NoteTableCommand.row) }
            Menu("Column") {
                groups(NoteTableCommand.column)
                Divider()
                Menu("Align Column") {
                    ForEach(NoteTableCommand.align, id: \.self) { command in
                        Toggle(command.title, isOn: Binding(get: { cell?.alignment == command.alignment }, set: { _ in editor?.tables.perform(command) }))
                    }
                }
            }
            ForEach(NoteTableCommand.table.flatMap(\.self), id: \.self) { command in Button(command == .convertToText ? "Convert Table to Text" : command.title) { editor?.tables.perform(command) } }
        }
        .disabled(cell == nil)
    }

    private func groups(_ all: [[NoteTableCommand]]) -> some View {
        ForEach(all, id: \.self) { group in
            Section { ForEach(group, id: \.self) { command in Button(command.title) { editor?.tables.perform(command) }.disabled(editor?.tables.can(command) != true) } }
        }
    }
}
