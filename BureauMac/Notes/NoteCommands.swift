import AppKit
import BureauKit
import SwiftUI

/// The menus for notes: Format, View › Zoom, and what the File, Edit and Items menus do to notes. Shortcuts follow Apple
/// Notes. Those Things uses for to-dos, such as ⌘K and ⇧⌘T, are the note's only while its text has the keyboard.
struct NoteCommands: Commands {
    let quickNote: QuickNoteController
    @FocusedValue(\.noteHost) private var focused
    /// Read so the items follow the size.
    @AppStorage(NoteZoom.key) private var zoom = Double(NoteZoom.normal)

    private var host: (any NoteHost)? { (quickNote.host ?? focused)?.host }
    /// The note being written in, or nil.
    private var editor: NoteEditor? { host?.shownEditor.flatMap { $0.isEditable && $0.isFocused ? $0 : nil } }

    private var showsNote: Bool { host?.shownEditor != nil }

    var body: some Commands {
        let _ = zoom
        CommandMenu("Format") {
            if let editor { NoteStyleItems(editor: editor, shortcuts: true) } else { NoteStyleItems(editor: nil, shortcuts: true).disabled(true) }
        }
        // After Import and Export's place in the File menu.
        CommandGroup(after: .importExport) {
            Button("Insert Image…") { host?.shownEditor?.choose(images: true) }.disabled(!showsNote || host?.shownEditor?.isEditable != true)
            Button("Insert File…") { host?.shownEditor?.choose(images: false) }.disabled(!showsNote || host?.shownEditor?.isEditable != true)
            Divider()
            Menu("Export as") {
                ForEach(NoteFileKind.allCases, id: \.self) { kind in
                    Button(kind.name + "…") { if let host { NoteSharing.export(kind, host) } }
                }
            }
            .disabled(!showsNote)
            NoteShareMenu(hasPage: host?.shownEditor?.note?.page != nil) { kind in if let editor = host?.shownEditor { NoteSharing.share(kind, editor) } }.disabled(!showsNote)
            Button("Publish…") { host?.shownEditor?.publish() }.disabled(!showsNote || host?.shownEditor?.isEditable != true)
        }
        CommandGroup(before: .sidebar) {
            if let model = host as? WindowModel, model.list.isNotes, model.list != .journal, !model.isSearching {
                NoteOrderItems(library: model.library, list: model.list)
            } else {
                Menu("Sort Notes By") {}.disabled(true)
                Button("Group Notes by Date") {}.disabled(true)
            }
            Divider()
            NotePageItems(editor: showsNote ? host?.shownEditor : nil)
            Divider()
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
            block(.title)
            block(.heading)
            block(.subheading)
            block(.body)
        }
        .disabled(editor?.cell != nil)
        Divider()
        item("Bold", .bold)
        item("Italic", .italic)
        item("Strikethrough", .strikethrough)
        item("Code", .code)
        item("Add Link…", .link)
        Divider()
        Group {
            block(.check)
            block(.bullet)
            block(.number)
            block(.quote)
        }
        .disabled(editor?.cell != nil)
        Divider()
        Group {
            item("Check Item", .tick).disabled(editor.map { $0.block != .check } ?? true)
            Menu("Checklist Items") {
                item("Check All", .tickAll(true))
                item("Uncheck All", .tickAll(false))
                item("Move Checked to Bottom", .moveTicked)
            }
            .disabled(editor.map { $0.block != .check } ?? true)
            item("Move Up", .move(up: true))
            item("Move Down", .move(up: false))
        }
        Divider()
        item("Insert Table", .table)
        NoteTableItems(editor: editor)
        Divider()
        item("Indent", .indent).disabled(editor.map { !$0.isInList } ?? true)
        item("Outdent", .outdent).disabled(editor.map { !$0.isInList } ?? true)
    }

    /// The commands' shortcuts, for the menu bar and for a key press where the menu bar can't be relied on: see `QuickNotePanel`.
    static let shortcuts: [NoteEditor.Command: KeyboardShortcut] = [
        .block(.title): .init("t", modifiers: [.command, .shift]), .block(.heading): .init("h", modifiers: [.command, .shift]),
        .block(.subheading): .init("j", modifiers: [.command, .shift]), .block(.body): .init("b", modifiers: [.command, .shift]),
        .bold: .init("b"), .italic: .init("i"), .strikethrough: .init("x", modifiers: [.command, .shift]), .link: .init("k"),
        .block(.check): .init("l", modifiers: [.command, .shift]), .block(.bullet): .init("7", modifiers: [.command, .shift]),
        .block(.number): .init("9", modifiers: [.command, .shift]), .block(.quote): .init("'"),
        .tick: .init("u", modifiers: [.command, .shift]), .table: .init("t", modifiers: [.command, .option]),
        .move(up: true): .init(.upArrow, modifiers: [.command, .control]), .move(up: false): .init(.downArrow, modifiers: [.command, .control]),
        .indent: .init("]"), .outdent: .init("["),
    ]

    static func command(for event: NSEvent) -> NoteEditor.Command? {
        // As the menus match them: by the letter, whatever Shift makes of it.
        // The arrows have no letter, only a key.
        guard let key = event.specialKey.map({ String($0.unicodeScalar) }) ?? event.characters(byApplyingModifiers: [])?.lowercased() else { return nil }
        let flags = event.modifierFlags
        var modifiers: EventModifiers = []
        for (flag, m) in [(NSEvent.ModifierFlags.command, EventModifiers.command), (.shift, .shift), (.option, .option), (.control, .control)] where flags.contains(flag) { modifiers.insert(m) }
        return shortcuts.first { String($0.value.key.character) == key && $0.value.modifiers == modifiers }?.key
    }

    private func block(_ b: MarkdownEditing.Block) -> some View {
        Toggle(NoteEditor.name(b), isOn: Binding(get: { editor?.block == b }, set: { _ in editor?.perform(.block(b)) }))
            .keyboardShortcut(shortcut(.block(b)))
    }

    private func item(_ title: String, _ command: NoteEditor.Command) -> some View {
        Button(title) { editor?.perform(command) }.keyboardShortcut(shortcut(command))
    }

    /// Only while there's a note to use them on, so they never hide a to-do command's.
    private func shortcut(_ command: NoteEditor.Command) -> KeyboardShortcut? { shortcuts && editor != nil ? Self.shortcuts[command] : nil }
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
