import BureauCore
import BureauKit
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Links in the open note: the list `>>` opens at the cursor, and the sheet for adding one or changing the one the cursor is in.
@Observable
final class NoteLinker {
    @ObservationIgnored private unowned let editor: NoteEditor
    @ObservationIgnored let library: Library
    @ObservationIgnored private let undo: () -> UndoManager?
    private(set) var completion: NoteCompletion?
    /// The sheet's, while it's open.
    var draft: LinkDraft?
    /// Where the `>>` is, and what the sheet is about, as the text changes around them.
    @ObservationIgnored private var mark: NoteSpot?
    @ObservationIgnored private var place: NoteSpot?
    /// The column of the cell it's for, whose words it's about rather than the text's.
    @ObservationIgnored private var column: Int?

    init(_ editor: NoteEditor, _ library: Library, undo: @escaping () -> UndoManager?) { (self.editor, self.library, self.undo) = (editor, library, undo) }

    private var view: NoteTextView { editor.view }

    // MARK: >>

    /// - Parameter inserted: what a key has just put in, or nil for any other change.
    func typed(_ inserted: String?) {
        // Only the second > opens it: not a paste, going back to an old one, or an input method's own.
        if inserted == ">", completion == nil, !editor.isReadOnly, view.isWriting,
           let query = LinkTyping.query(view.text, at: view.selectedRange.location), query.words.isEmpty {
            completion = NoteCompletion(query, for: editor.id, in: library)
            mark = editor.spot(query.range.location, isStart: true)
            show()
        } else { moved() }
    }

    /// The cursor or the text moved: the list follows what's typed, and goes when the cursor leaves it.
    func moved() {
        guard let completion, let mark else { return }
        let selection = view.selectedRange
        guard selection.length == 0, let query = LinkTyping.query(view.text, at: selection.location), query.range.location == mark.location else { return closeCompletion() }
        completion.update(query, for: editor.id, in: library)
        show()
    }

    func closeCompletion() {
        guard completion != nil else { return }
        (completion, mark) = (nil, nil)
        editor.page.show(nil, at: 0) { _ in }
    }

    private func show() {
        guard let completion, let mark else { return }
        editor.page.show(completion, at: mark.location) { [weak self] in self?.take($0) }
    }

    /// Whether the arrows, Return and Esc are the list's.
    var takesKeys: Bool { editor.page.showsChoices && view.markedTextRange == nil && !editor.tables.isComposing }

    func move(by n: Int) {
        completion?.move(by: n)
        // The cursor stays in the text, so VoiceOver is told.
        if let words = completion?.choice?.spoken { UIAccessibility.post(notification: .announcement, argument: words) }
    }

    /// Return or Tab. False when they're the text's after all.
    func takeHighlighted() -> Bool {
        guard takesKeys else { return false }
        guard let choice = completion?.choice else { closeCompletion(); return false }
        take(choice)
        return true
    }

    func take(_ choice: NoteLinkChoice) {
        // A word may still be being composed, or have been corrected just now, which can move or close the list.
        editor.finishComposing()
        guard let completion else { return }
        closeCompletion()
        guard let edit = completion.take(choice, for: editor.id, in: library, undo: undo()) else { return }
        editor.apply(edit, name: "Add Link")
    }

    // MARK: The sheet

    /// The link the cursor is in, or a new one. What's been copied isn't looked at: iOS would ask me about it each time.
    func edit() {
        guard !editor.isReadOnly, draft == nil else { return }
        closeCompletion()
        editor.finishComposing()
        let cell = editor.tables.place, field: UITextView = cell == nil ? view : view.cell
        guard let new = LinkDraft(field.text, at: field.selectedRange, note: editor.id, in: library) else { return UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        column = cell?.column
        place = cell == nil ? editor.spot(new.range.location, isStart: new.range.length > 0) : editor.spot(editor.tables.location)
        draft = new
    }

    func finish(removing: Bool = false) {
        guard let draft, let place else { return }
        self.draft = nil
        self.place = nil
        editor.finishComposing()
        if let column {
            self.column = nil
            if editor.tables.reopen(column: column, at: place.location) { editor.tables.finish(draft, removing: removing) }
            return
        }
        let s = view.text as NSString, was = NSRange(location: min(place.location, s.length), length: draft.original.utf16.count)
        // Written over from elsewhere since, it isn't there to replace.
        let isThere = NSMaxRange(was) <= s.length && s.substring(with: was) == draft.original, at = isThere ? was : NSRange(location: was.location, length: 0)
        if removing {
            if isThere, let link = draft.link { editor.apply(draft.edit(link.words, in: view.text, at: at), name: "Remove Link") }
        } else if let new = draft.markdown, new != draft.original { editor.apply(draft.edit(new, in: view.text, at: at), name: draft.link == nil ? "Add Link" : "Edit Link") }
    }

    /// Back to writing, once the sheet has gone.
    func sheetClosed() {
        (place, column) = (nil, nil)
        editor.tables.isOpen ? editor.focusCell() : editor.page.focus(view)
    }

    // MARK: The edit menu

    /// What can be done with the link that's selected or has the cursor in it.
    func menu(for range: NSRange) -> UIMenu? {
        guard let link = MarkdownEditing.link(in: view.text, at: range) else { return nil }
        var items: [UIAction] = []
        if let url = NoteEditor.url(link.url) {
            items = [UIAction(title: "Open Link", image: UIImage(systemName: "arrow.up.forward")) { [weak self] _ in self?.editor.follow(link.url) },
                     UIAction(title: "Copy Link", image: UIImage(systemName: "document.on.document")) { [library] _ in
                         if let id = RecordLink.id(link.url) { Self.copy(id, in: library.snapshot) } else { UIPasteboard.general.string = url.absoluteString }
                     }]
        }
        if !editor.isReadOnly {
            items.append(UIAction(title: "Edit Link…", image: UIImage(systemName: "pencil")) { [weak self] _ in self?.edit() })
            if !link.isBare { items.append(UIAction(title: "Remove Link", image: UIImage(systemName: "xmark")) { [weak self] _ in self?.remove(link) }) }
        }
        return UIMenu(options: .displayInline, children: items)
    }

    /// Takes the link away and leaves its words, unless it has changed since the menu opened.
    func remove(_ link: MarkdownEditing.Link) {
        editor.finishComposing()
        guard MarkdownEditing.link(in: view.text, at: link.range) == link else { return }
        editor.apply(MarkdownEditing.unlink(link), name: "Remove Link")
    }

    /// Copy Link on a note or a to-do: its address, and its title too, which is what's pasted in a note.
    static func copy(_ id: UUID, in s: LibrarySnapshot) {
        var item: [String: Any] = [UTType.utf8PlainText.identifier: RecordLink.url(id)]
        if let title = s.title(of: id) { item[UTType.html.identifier] = Data(RecordLink.html(title, id).utf8) }
        UIPasteboard.general.setItems([item])
    }
}

/// Adding a link, or changing one: what it goes to, its words, and what matches as I type.
struct LinkSheet: View {
    @Bindable var draft: LinkDraft
    let done: () -> Void
    let remove: () -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    var body: some View {
        let choices = draft.choices
        NavigationStack {
            List {
                Section {
                    TextField("Address, or a note’s title", text: $draft.address)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.webSearch).submitLabel(.done)
                        .focused($focused)
                        .onKeyPress(.downArrow) { move(1, choices) }
                        .onKeyPress(.upArrow) { move(-1, choices) }
                        .accessibilityIdentifier("linkAddress")
                    TextField(draft.target == nil ? "Name (optional)" : draft.address, text: $draft.name).submitLabel(.done).accessibilityLabel("Name").accessibilityIdentifier("linkName")
                }
                .onSubmit { submit(choices) }
                .listRowBackground(Palette.trayRow)
                if let warning = draft.warning { Text(warning).font(.subheadline).foregroundStyle(Palette.muted).listRowBackground(Color.clear) }
                if !choices.isEmpty {
                    Section(draft.address.isEmpty ? "Recent Notes" : "In Bureau") {
                        ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                            Button { draft.choose(c) } label: {
                                HStack(spacing: 12) {
                                    Glyph(c.symbol, size: 17).foregroundStyle(c.symbol == "note.text" ? Palette.note : Palette.metaIcon).frame(width: 22)
                                    Text(c.title).foregroundStyle(Palette.ink).layoutPriority(1)
                                    Spacer(minLength: 8)
                                    if let place = c.place { Text(place).font(.subheadline).foregroundStyle(Palette.muted) }
                                }
                                .lineLimit(1)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(i == draft.highlighted ? Palette.rowSelection : Palette.trayRow)
                            .accessibilityLabel(c.spoken)
                        }
                    }
                } else if draft.url == nil, !draft.address.allSatisfy(\.isWhitespace) {
                    Text("Nothing matches, and it isn’t an address.").foregroundStyle(Palette.muted).listRowBackground(Color.clear)
                }
                if draft.canRemove {
                    Section { Button("Remove Link", role: .destructive, action: remove) }.listRowBackground(Palette.trayRow)
                }
            }
            .scrollContentBackground(.hidden)
            .background(Palette.tray)
            .navigationTitle(draft.link == nil ? "Add Link" : "Edit Link").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark", role: .close) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button(draft.link == nil ? "Add" : "Done", systemImage: "checkmark", role: .confirm, action: done).disabled(draft.url == nil) }
            }
        }
        .presentationDetents([.medium, .large])
        .onAppear { focused = true }
    }

    private func move(_ n: Int, _ choices: [NoteLinkChoice]) -> KeyPress.Result {
        guard !choices.isEmpty else { return .ignored }
        draft.highlighted = ((draft.highlighted ?? (n > 0 ? -1 : 0)) + n + choices.count) % choices.count
        return .handled
    }

    /// Return takes the row that's highlighted, then the link.
    private func submit(_ choices: [NoteLinkChoice]) {
        if let i = draft.highlighted, choices.indices.contains(i) { draft.choose(choices[i]); focused = true } else if draft.url != nil { done() }
    }
}
