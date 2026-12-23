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
            Divider()
            Menu("Export as") {
                ForEach(NoteFileKind.allCases, id: \.self) { kind in
                    Button(kind.name + "…") { if let host { NoteSharing.export(kind, host) } }
                }
            }
            .disabled(!showsNote)
            NoteShareMenu { kind in if let editor = host?.noteEditor { NoteSharing.share(kind, editor) } }.disabled(!showsNote)
            Button("Publish…") { host?.noteEditor?.publish() }.disabled(!showsNote || host?.noteEditor?.isEditable != true)
        }
        CommandGroup(before: .sidebar) {
            if let model = host as? WindowModel, model.list.isNotes, model.list != .journal, !model.isSearching {
                NoteOrderItems(library: model.library, list: model.list)
            } else {
                Menu("Sort Notes By") {}.disabled(true)
                Button("Group Notes by Date") {}.disabled(true)
            }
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
        Group {
            item("Check Item", .tick, "u", [.command, .shift]).disabled(editor.map { $0.block != .check } ?? true)
            Menu("Checklist Items") {
                item("Check All", .tickAll(true))
                item("Uncheck All", .tickAll(false))
                item("Move Checked to Bottom", .moveTicked)
            }
            .disabled(editor.map { $0.block != .check } ?? true)
            item("Move Up", .move(up: true), .upArrow, [.command, .control])
            item("Move Down", .move(up: false), .downArrow, [.command, .control])
        }
        Divider()
        item("Insert Table", .table, "t", [.command, .option])
        NoteTableItems(editor: editor)
        Divider()
        item("Indent", .indent, "]").disabled(editor.map { !$0.isInList } ?? true)
        item("Outdent", .outdent, "[").disabled(editor.map { !$0.isInList } ?? true)
    }

    /// The same shortcuts for a key press, where the menu bar can't be relied on: see `QuickNotePanel`.
    static func command(for event: NSEvent) -> NoteEditor.Command? {
        // As the menus match them: by the letter, whatever Shift makes of it.
        guard let key = event.characters(byApplyingModifiers: [])?.lowercased() else { return nil }
        return switch event.modifierFlags.intersection([.command, .shift, .option, .control]) {
        case [.command, .shift]:
            switch key {
            case "t": .block(.title)
            case "h": .block(.heading)
            case "j": .block(.subheading)
            case "b": .block(.body)
            case "x": .strikethrough
            case "l": .block(.check)
            case "7": .block(.bullet)
            case "9": .block(.number)
            case "u": .tick
            default: nil
            }
        case .command:
            switch key {
            case "b": .bold
            case "i": .italic
            case "k": .link
            case "'": .block(.quote)
            case "]": .indent
            case "[": .outdent
            default: nil
            }
        case [.command, .option]: key == "t" ? .table : nil
        case [.command, .control]:
            switch event.specialKey {
            case .upArrow: .move(up: true)
            case .downArrow: .move(up: false)
            default: nil
            }
        default: nil
        }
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
