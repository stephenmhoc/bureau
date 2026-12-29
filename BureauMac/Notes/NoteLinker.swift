import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// Links in one note: the list `>>` opens at the cursor, ⌘K's popover, and following a link.
final class NoteLinker: NSObject, NSPopoverDelegate {
    private unowned let editor: NoteEditor
    private(set) var completion: NoteCompletion?
    /// Where the `>>` is, as the text changes around it.
    private var mark: UUID?
    private var panel: NSPanel?
    private(set) var popover: NSPopover?
    private(set) var draft: (LinkDraft, place: UUID)?
    /// The column of the cell it's for, whose words it's about rather than the text's.
    private var column: Int?
    /// Set by tests, since the Mac's is the person's.
    var pasteboard = NSPasteboard.general

    init(_ editor: NoteEditor) { self.editor = editor }

    // MARK: >>

    /// - Parameter inserted: what a key has just put in, or nil for any other change.
    func typed(_ inserted: String?) {
        // Only the second > opens it: not a paste, going back to an old one, or an input method's own.
        if inserted == ">", completion == nil, popover == nil, editor.isEditable, editor.page.window != nil, editor.page.isWriting,
           let query = LinkTyping.query(editor.page.string, at: editor.page.selectedRange().location), query.words.isEmpty {
            completion = NoteCompletion(query, for: editor.id, in: editor.library)
            mark = editor.keepPlace(NSRange(location: query.range.location, length: 2))
            show()
        } else { moved() }
    }

    /// The cursor or the text moved: the list follows what's typed, and goes when the cursor leaves it.
    func moved() {
        guard let completion, let mark else { return }
        let selection = editor.page.selectedRange()
        guard selection.length == 0, let query = LinkTyping.query(editor.page.string, at: selection.location), query.range.location == editor.place(mark).location else { return closeCompletion() }
        completion.update(query, for: editor.id, in: editor.library)
        show()
    }

    func closeCompletion() {
        guard completion != nil else { return }
        completion = nil
        mark.map(editor.forgetPlace)
        mark = nil
        NotificationCenter.default.removeObserver(self, name: NSView.boundsDidChangeNotification, object: nil)
        closePanel()
    }

    private func closePanel() {
        if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil) }
        panel = nil
    }

    enum Key { case up, down, take, leave }

    /// - Returns: whether the list had a use for it. While a word is being composed, keys are the input method's.
    func key(_ key: Key) -> Bool {
        guard let completion, !completion.choices.isEmpty, !editor.isComposing else { return false }
        switch key {
        case .up: completion.move(by: -1)
        case .down: completion.move(by: 1)
        case .leave: closeCompletion(); return true
        case .take:
            guard let choice = completion.choice else { closeCompletion(); return false }
            take(choice)
            return true
        }
        announce()
        return true
    }

    func take(_ choice: NoteLinkChoice) {
        // Clicked while a word is still being composed: that's typed first, and may move or close the list.
        editor.finishComposing()
        guard let completion else { return }
        // Closed first, since making a note changes the library under it.
        closeCompletion()
        guard let edit = completion.take(choice, for: editor.id, in: editor.library, undo: editor.undoManager() ?? editor.page.window?.undoManager) else { return }
        editor.apply(edit, name: "Add Link")
        if !editor.tables.isOpen { editor.page.scrollRangeToVisible(editor.page.selectedRange()) }
    }

    private func show() {
        guard let completion, let window = editor.page.window, let mark else { return }
        guard !completion.choices.isEmpty else { return closePanel() }
        let new = panel == nil, panel = self.panel ?? {
            let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.level = window.level
            panel.isReleasedWhenClosed = false
            panel.animationBehavior = .none
            panel.appearance = editor.page.effectiveAppearance
            let rows = NoteCompletionRows(completion: completion) { [weak self] in self?.take($0) }
                .frame(width: NoteCompletionRows.width)
                // Tinted enough that the note doesn't show through.
                .background(Palette.card.opacity(0.7), in: .rect(cornerRadius: 11))
                .glassEffect(.regular, in: .rect(cornerRadius: 11))
            panel.contentView = CompletionHost(rootView: rows)
            return panel
        }()
        self.panel = panel
        let size = NSSize(width: NoteCompletionRows.width, height: NoteCompletionRows.height(completion.choices.count))
        // It stays by the `>>` rather than running along with the words.
        let at = editor.screenRect(editor.place(mark)), screen = window.screen?.visibleFrame ?? .infinite
        guard editor.page.window?.convertToScreen(editor.scroll.convert(editor.scroll.bounds, to: nil)).intersects(at) == true else { return closeCompletion() }
        let isBelow = at.minY - 4 - size.height >= screen.minY
        panel.setFrame(NSRect(x: min(max(at.minX - 34, screen.minX + 4), screen.maxX - size.width - 4), y: isBelow ? at.minY - 4 - size.height : at.maxY + 4, width: size.width, height: size.height), display: true)
        guard new else { return }
        window.addChildWindow(panel, ordered: .above)
        editor.scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: editor.scroll.contentView)
        announce()
    }

    @objc private func scrolled() { if completion != nil { show() } }

    /// The keyboard stays in the text, so VoiceOver is told what's highlighted.
    private func announce() {
        guard let words = completion?.choice?.spoken else { return }
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: ⌘K

    /// The link the cursor is in, or a new one. An address that's been copied is offered for it.
    func edit(_ link: MarkdownEditing.Link? = nil) {
        guard editor.isEditable, !editor.isComposing, popover == nil else { return }
        closeCompletion()
        editor.finishComposing()
        let copied = pasteboard.words?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cell = link == nil ? editor.tables.place : nil, words = cell == nil ? editor.text : editor.page.cell.string
        let selection = link?.range ?? (cell == nil ? editor.selection : editor.page.cell.selectedRange())
        guard NSMaxRange(selection) <= words.utf16.count, let window = editor.page.window,
              let new = LinkDraft(words, at: selection, note: editor.id, in: editor.library, copied: copied.flatMap { NoteLinks.isAddress($0) || RecordLink.id($0) != nil ? $0 : nil }) else { return NSSound.beep() }
        if !editor.tables.isOpen { editor.page.scrollRangeToVisible(new.range) }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: LinkForm(draft: new, isNew: new.link == nil, done: { [weak self] in self?.finish() }, remove: { [weak self] in self?.finish(removing: true) }))
        column = cell?.column
        draft = (new, editor.keepPlace(cell == nil ? new.range : NSRange(location: editor.tables.location, length: 0)))
        self.popover = popover
        let page = editor.page, screen = editor.screenRect(cell == nil ? new.range : editor.selection)
        var at = page.convert(window.convertFromScreen(screen), from: nil).intersection(page.visibleRect)
        if at.isNull { at = NSRect(origin: NSPoint(x: page.visibleRect.midX, y: page.visibleRect.midY), size: .zero) }
        popover.show(relativeTo: at.insetBy(dx: -1, dy: -1), of: page, preferredEdge: .maxY)
    }

    /// Takes the link away and leaves its words.
    func remove(_ link: MarkdownEditing.Link) {
        editor.finishComposing()
        // The menu was opened a moment ago, and the text may have changed since.
        guard let now = MarkdownEditing.link(in: editor.text, at: NSRange(location: min(link.range.location + 1, editor.text.utf16.count), length: 0)), now == link else { return }
        editor.apply(MarkdownEditing.unlink(now), name: "Remove Link")
    }

    func finish(removing: Bool = false) {
        guard let (draft, key) = draft else { return }
        editor.finishComposing()
        let place = editor.place(key), column = column
        popover?.close()
        if let column {
            if editor.tables.reopen(column: column, at: place.location) { editor.tables.finish(draft, removing: removing) }
            return
        }
        if removing {
            // One written over from elsewhere since isn't there to remove.
            if let link = draft.link, (editor.text as NSString).substring(with: place) == draft.original { editor.apply(draft.edit(link.words, in: editor.text, at: place), name: "Remove Link") }
        } else if let new = draft.markdown, new != draft.original { editor.apply(draft.edit(new, in: editor.text, at: place), name: draft.link == nil ? "Add Link" : "Edit Link") }
        if !editor.tables.isOpen { editor.page.focusWhenReady() }
    }

    func popoverWillClose(_ notification: Notification) {
        if let draft { editor.forgetPlace(draft.place) }
        (popover, draft, column) = (nil, nil, nil)
    }

    // MARK: Following

    /// Something in Bureau opens in Bureau, whichever app the Mac would give the link to.
    func follow(_ url: URL, inNewWindow: Bool = false) {
        guard case .route(let route)? = AppLink(url) else { NSWorkspace.shared.open(url); return }
        follow(route, inNewWindow: inNewWindow)
    }

    func follow(_ route: AppRoute, inNewWindow: Bool = false) {
        if let why = editor.library.problem(route) { editor.problem = why; return }
        closeCompletion()
        editor.onFollow(route, inNewWindow)
    }
}

/// The list isn't in the key window, and a click on it is still a choice.
private final class CompletionHost<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// ⌘K: what to link to, and the words.
struct LinkForm: View {
    @Bindable var draft: LinkDraft
    let isNew: Bool
    let done: () -> Void
    let remove: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        let choices = draft.choices
        VStack(alignment: .leading, spacing: 10) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8, verticalSpacing: 8) {
                GridRow {
                    Text("Link to").foregroundStyle(.secondary).gridColumnAlignment(.trailing)
                    TextField("Link to", text: $draft.address, prompt: Text("Address, or a note’s title"))
                        .focused($focused)
                        .modifier(PickerKeys(highlighted: $draft.highlighted, count: choices.count))
                        .accessibilityIdentifier("linkAddress")
                }
                GridRow {
                    Text("Name").foregroundStyle(.secondary)
                    TextField("Name", text: $draft.name, prompt: Text(draft.target == nil ? "Optional" : draft.address)).accessibilityIdentifier("linkName")
                }
            }
            .labelsHidden()
            .textFieldStyle(.roundedBorder)
            .onSubmit { submit(choices) }
            if !choices.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    if draft.address.isEmpty { Text("Recent Notes").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary).padding(.horizontal, 8).padding(.bottom, 3) }
                    ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                        PickerRow(title: c.title, symbol: c.symbol, detail: c.place, highlighted: i == draft.highlighted) { draft.choose(c) }.lineLimit(1)
                    }
                }
            } else if draft.url == nil {
                Text(draft.address.allSatisfy(\.isWhitespace) ? "Type an address or a note’s title." : "Nothing matches, and it isn’t an address.").font(.callout).foregroundStyle(.secondary).padding(.horizontal, 8)
            }
            if let warning = draft.warning { Text(warning).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 8) }
            HStack {
                if draft.canRemove { Button("Remove Link", role: .destructive, action: remove) }
                Spacer()
                Button(isNew ? "Add Link" : "Done") { submit([]) }.buttonStyle(.borderedProminent).disabled(draft.url == nil)
            }
        }
        .padding(14)
        .frame(width: 340)
        .onAppear { focused = true }
    }

    /// Return takes the row that's highlighted, then the link.
    private func submit(_ choices: [NoteLinkChoice]) {
        if let i = draft.highlighted, choices.indices.contains(i) { draft.choose(choices[i]) } else if draft.url != nil { done() }
    }
}
