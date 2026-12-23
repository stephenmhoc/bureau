import AppKit
import BureauCore
import BureauKit
import BureauPublish
import Observation
import SwiftUI

/// One note open in one window: the page it's written on, kept in step with its `NoteSession`, and everything the menus
/// and the toolbar do to it. It outlives the view that shows it, so going to another note and back keeps the place and Undo.
///
/// The session's text can change at any time: another window, another device, or a merge as it's saved. Those changes go
/// into the page as small edits, which keeps the selection, what's on screen, and Undo. While an input method is composing
/// they wait, and what was composed is merged with them.
@Observable
final class NoteEditor: NSObject, Identifiable, NSTextViewDelegate {
    let session: NoteSession
    let library: Library
    /// A journal entry: read, not written, in its night colours.
    let isNight: Bool

    @ObservationIgnored let page: NoteTextView
    @ObservationIgnored let scroll = NoteScrollView()
    @ObservationIgnored private(set) var styler: NoteStyler
    @ObservationIgnored private(set) var history = NoteHistory()
    @ObservationIgnored let files: NoteFiles
    let review: NoteReview
    /// The text the page and the session last agreed on.
    @ObservationIgnored private(set) var text: String

    /// Whether the text, rather than the title or the list, has the keyboard.
    private(set) var isFocused = false
    /// The find bar is open, and ⌘F and ⌘G are its.
    private(set) var isFinding = false
    /// How it's shown when it's handwritten: as I chose, or with its text until I leave it, for something that needed that.
    private(set) var shows = PageMode.saved
    /// The kind of block the cursor is in, for the Format menu's ticks.
    private(set) var block: MarkdownEditing.Block = .body
    private(set) var isInList = false
    private(set) var hasSelection = false
    /// The cell being written in, for the menus. nil outside tables.
    private(set) var cell: NoteCellState?
    /// The popovers for linking a to-do and for moving the note.
    var isLinking = false
    var isMoving = false
    var isTagging = false
    /// The publish sheet, while it's open, and what it publishes with. Set by the window.
    var publishDraft: PublishDraft?
    var publishing: Publishing?
    /// Why an image or file couldn't be added, opened or saved, until it's been read.
    var problem: String?

    /// Esc in the page.
    @ObservationIgnored var onEscape: () -> Void = {}
    /// Shows a to-do, in the window the note is in or another.
    @ObservationIgnored var onOpenTodo: (UUID) -> Void = { _ in }
    @ObservationIgnored var onShowHistory: () -> Void = {}
    @ObservationIgnored var onOpenList: (ListID) -> Void = { _ in }
    /// Shows what a link in the note goes to, in this window or a new one.
    @ObservationIgnored var onFollow: (AppRoute, _ inNewWindow: Bool) -> Void = { _, _ in }
    @ObservationIgnored var undoManager: () -> UndoManager? = { nil }
    @ObservationIgnored private(set) lazy var linking = NoteLinker(self)

    @ObservationIgnored private(set) lazy var tables = NoteTableEditor(self)
    /// An edit made in a table's cell, which follows it by itself.
    @ObservationIgnored private var cellEdit: NoteHistory.Change?
    @ObservationIgnored private var hasKeyboard = false
    /// The lines showing their Markdown marks.
    @ObservationIgnored private var activeLines: NSRange?
    @ObservationIgnored private var isApplying = false
    /// The command making the change under way, and where it leaves the selection.
    @ObservationIgnored private var editName: String?
    @ObservationIgnored private var editSelection: NSRange?
    @ObservationIgnored private var edited: NSRange?
    @ObservationIgnored private var selectionBefore = NSRange()
    @ObservationIgnored private var lastTyped = Date.distantPast
    /// When text last came in from elsewhere.
    @ObservationIgnored private(set) var arrived = Date.distantPast
    /// Places in the text to come back to, such as where an image goes once it's ready, which move as it changes.
    @ObservationIgnored private var places: [UUID: NSRange] = [:]
    /// Where to go once the page is laid out: see `NoteArrival`.
    @ObservationIgnored var arrival: NoteArrival?
    private static let open = NSHashTable<NoteEditor>.weakObjects()

    var id: UUID { session.id }
    var isEditable: Bool { !isNight }
    var note: Note? { library.snapshot.note(id) }

    init(_ session: NoteSession, in library: Library, app: AppModel? = nil) {
        self.session = session
        self.library = library
        isNight = library.snapshot.note(session.id)?.kind == .journal
        text = session.text
        styler = NoteStyler(size: NoteZoom.size)
        page = NoteTextView(title: NoteTitleView())
        files = NoteFiles(app: app)
        review = NoteReview(session.id, library: library, app: app)
        super.init()
        page.editor = self
        page.marks.files = files
        files.editor = self
        review.editor = self
        page.title.editor = self
        page.delegate = self
        page.isEditable = isEditable
        page.title.isEditable = isEditable
        page.string = text
        page.title.show(session.title)
        page.setSelectedRange(NSRange(location: 0, length: 0))
        arrive()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = true
        scroll.documentView = page
        if isNight { scroll.appearance = NSAppearance(named: .darkAqua) }
        scroll.onScroll = { [weak self] in self?.arrival = nil }
        scroll.onFindBar = { [weak self] in self?.isFinding = $0 }
        restyle()
        updateFormat()
        observe()
        // Whoever saves it, such as another window about to delete the note.
        session.beforeSaving(self) { [weak self] in self?.handOver() }
        Self.open.add(self)
    }

    // MARK: Keeping in step

    private func observe() {
        withObservationTracking {
            _ = session.text
            _ = session.title
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.pull()
                self?.observe()
            }
        }
    }

    /// Takes in text that came from elsewhere.
    func pull() {
        page.title.handOver()
        page.title.show(session.title)
        page.layOutPage()
        guard !page.hasMarkedText(), !tables.isComposing, !isApplying, !session.text.utf16.elementsEqual(text.utf16) else { return }
        // Typed since, in this same moment: that goes in first, merged.
        if isBehind { return typed() }
        apply(TextEdit.edits(from: text, to: session.text), remote: true)
        text = session.text
        tables.follow()
        selectionMoved()
        // What arrived can have made a table of the line the cursor is on.
        let selection = page.selectedRange()
        if !tables.isOpen, isEditable, page.window?.firstResponder === page, selection.length == 0, tableRange(at: selection.location) != nil { tables.open(at: selection) }
    }

    /// Puts the page and the session in step, whichever has changed.
    func takeIn() { if isBehind { typed() } else { pull() } }

    /// Whether the page has something `text` doesn't. Not `!=`, to which two ways to write an accent are the same.
    private var isBehind: Bool { !page.string.utf16.elementsEqual(text.utf16) }

    /// Takes in a word that an input method has only just finished with, before a command counts on `text`.
    func catchUp() { if !isApplying, !page.hasMarkedText(), isBehind { typed() } }

    /// The page's text changed here: typing, a paste, a correction, a command.
    private func typed() {
        let now = String(decoding: Array(page.string.utf16), as: UTF16.self)
        arrival = nil
        // Nothing new after all, such as composing that was given up: what arrived meanwhile can go in now.
        guard let change = cellEdit ?? NoteHistory.Change(from: text, to: now) else { return pull() }
        if Date().timeIntervalSince(lastTyped) > 4 || max(UndoTimes.made(undoManager() ?? page.window?.undoManager), UndoTimes.made(page.title.undo)) > history.made { history.close() }
        lastTyped = Date()
        movePlaces(over: change)
        if cellEdit == nil { tables.moved(over: change) }
        let base = text, name = editName ?? NoteHistory.typing
        var changes = [change], styled = NSRange(location: change.location, length: change.inserted.utf16.count)
        // Among lines that are alike, what changed can be found further on than where it was put.
        if let edited { styled = NSUnionRange(styled, edited) }
        // A list's numbers follow its items, as part of the same step.
        let numbers = cellEdit != nil ? [] : MarkdownEditing.renumbering(from: base, to: now, change: change.removedRange, length: change.inserted.utf16.count, isCommand: ![NoteHistory.typing, Self.paste].contains(name), isPaste: name == Self.paste)
        if !numbers.isEmpty {
            var selection = editSelection ?? page.selectedRange()
            isApplying = true
            for e in numbers {
                let c = NoteHistory.Change(location: e.range.location, removed: (page.string as NSString).substring(with: e.range), inserted: e.text)
                page.textStorage?.replaceCharacters(in: e.range, with: e.text)
                movePlaces(over: c)
                tables.moved(over: c)
                changes.append(c)
                let a = c.moved(selection.location), b = c.moved(NSMaxRange(selection)), from = c.moved(styled.location), to = max(c.moved(NSMaxRange(styled)), NSMaxRange(e.range) + e.text.utf16.count - e.range.length)
                selection = NSRange(location: a, length: max(0, b - a))
                styled = NSRange(location: min(from, e.range.location), length: to - min(from, e.range.location))
            }
            page.setSelectedRange(selection)
            isApplying = false
            if editSelection != nil { editSelection = selection }
        }
        history.record(changes, name: name, before: selectionBefore, after: editSelection ?? page.selectedRange())
        text = numbers.isEmpty ? now : String(decoding: Array(page.string.utf16), as: UTF16.self)
        // Typing in a cell leaves its line the row it was.
        if let cellEdit, tables.isOpen, !(cellEdit.removed + cellEdit.inserted).contains(where: \.isNewline), let storage = page.textStorage {
            styleTables(storage, around: styled, isGrid: true)
            styleFiles(around: styled)
        } else {
            // The line the cursor was on when it isn't there now, as after deleting a selection that went on from it.
            let left = activeLines.map { changes.reduce($0.location) { $1.moved($0) } }
            style(around: styled)
            if let left, left <= page.string.utf16.count, activeLines.map({ NSLocationInRange(left, $0) || left == NSMaxRange($0) }) != true { style(around: NSRange(location: left, length: 0)) }
        }
        if cellEdit == nil { tables.follow() }
        session.edit(text: text, from: base)
        if session.text != text { pull() }
        updateFormat()
        linking.typed(name == NoteHistory.typing && change.removed.isEmpty ? change.inserted : nil)
    }

    /// Puts replacements into the page, last first, without them counting as typing.
    private func apply(_ edits: [TextEdit], remote: Bool) {
        guard !edits.isEmpty, let storage = page.textStorage else { return }
        isApplying = true
        defer { isApplying = false }
        var selection = page.selectedRange()
        let anchor = remote ? firstLineShown() : nil
        if remote { arrived = Date() }
        var anchorAt = anchor?.character ?? 0
        for e in edits where NSMaxRange(e.range) <= storage.length {
            let old = (storage.string as NSString).substring(with: e.range)
            storage.replaceCharacters(in: e.range, with: e.text)
            let change = NoteHistory.Change(location: e.range.location, removed: old, inserted: e.text)
            movePlaces(over: change)
            tables.moved(over: change)
            if remote {
                history.rebase(over: change)
                let a = change.moved(selection.location), b = change.moved(NSMaxRange(selection))
                selection = NSRange(location: a, length: max(0, b - a))
                anchorAt = change.moved(anchorAt)
            }
        }
        // Everything, when it's in many places, which is rare; otherwise only the lines it's in.
        if edits.count == 1, let e = edits.first { style(around: NSRange(location: e.range.location, length: e.text.utf16.count)) } else { restyle() }
        if remote {
            page.setSelectedRange(selection)
            if let anchor { scroll(to: anchorAt, offset: anchor.offset) }
        }
        page.needsDisplay = true
    }

    /// The first character on screen and how far below the top it is, to keep the page still as text above it changes.
    func firstLineShown() -> (character: Int, offset: CGFloat)? {
        guard let container = page.textContainer, page.window != nil, !page.hidesText, (page.textStorage?.length ?? 0) > 0 else { return nil }
        let shown = page.visibleRect.minY - page.textContainerOrigin.y
        guard shown > 0 else { return nil }
        let glyph = page.marks.glyphIndex(for: NSPoint(x: 0, y: shown), in: container)
        return (page.marks.characterIndexForGlyph(at: glyph), page.marks.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY - shown)
    }

    func scroll(to character: Int, offset: CGFloat) {
        let length = page.textStorage?.length ?? 0
        guard length > 0 else { return }
        page.marks.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(character + 1, length)))
        let line = page.marks.lineFragmentRect(forGlyphAt: page.marks.glyphIndexForCharacter(at: min(character, length - 1)), effectiveRange: nil)
        let clip = scroll.contentView, y = line.minY - offset + page.textContainerOrigin.y
        let delta = y - page.visibleRect.minY
        guard abs(delta) > 0.5 else { return }
        // Not above the top. The bottom is left alone: the page may still be growing.
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: max(clip.bounds.minY + delta, -scroll.contentInsets.top)))
        scroll.reflectScrolledClipView(clip)
    }

    func titleChanged(_ new: String) {
        session.edit(title: new)
        page.layOutPage()
    }

    /// Hands everything on the page to the session, what's being composed too, and writes it.
    func flush() {
        handOver()
        session.save()
        keepReadingPlace()
    }

    private func handOver() {
        page.commitComposing()
        page.title.commitComposing()
        tables.settle()
        page.title.handOver()
        catchUp()
    }

    /// For quitting, sleep and disconnecting: every note open in any window.
    static func saveAll() { for editor in open.allObjects { editor.flush() } }

    // MARK: Delegate

    func textView(_ view: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        guard !isApplying, !view.hasMarkedText() else { return true }
        selectionBefore = view.selectedRange()
        // Commands know where tables are; anything else that would run words into one goes beside it instead.
        guard editName == nil, !page.isComposing, let new = replacementString, let storage = page.textStorage,
              let edit = MarkdownTable.protecting(storage.mutableString, range, new, table: { tableRange(at: $0) }) else { return true }
        apply(edit, name: NoteHistory.typing)
        return false
    }

    func textDidChange(_ notification: Notification) {
        guard !isApplying, !page.hasMarkedText() else { return }
        typed()
        page.typingAttributes = styler.base
        // A command says where the cursor goes, in a moment.
        if editSelection == nil { enterTable() }
    }

    /// A link into Bureau says what it goes to now, which may have been renamed since.
    func textView(_ view: NSTextView, willDisplayToolTip tooltip: String, forCharacterAt index: Int) -> String? {
        guard let id = RecordLink.id(tooltip) else { return tooltip }
        return library.snapshot.title(of: id) ?? "Deleted, or not on this Mac"
    }

    /// The cursor never stops inside a list's mark, which isn't there to see: it goes to the words, or on to the line above.
    func textView(_ view: NSTextView, willChangeSelectionFromCharacterRange old: NSRange, toCharacterRange new: NSRange) -> NSRange {
        guard !isApplying, !view.hasMarkedText(), let storage = page.textStorage else { return new }
        lastSelection = old
        if new.length > 0 {
            // Find shows what it's found in a cell.
            if isFinding, let (range, grid) = NoteTables.table(at: new.location, in: storage) {
                var t = grid.table
                t.start = range.location
                let cell = t.cell(at: new.location).place
                if NSMaxRange(new) <= NSMaxRange(t.range(cell.row, cell.column)) { return new }
            }
            return NoteTables.whole(new, from: old, in: storage)
        }
        // From a selected table the cursor goes to either side of it.
        if old.length > 0, let t = tableRange(at: new.location), old.location <= t.location, NSMaxRange(old) >= NSMaxRange(t) - 1 {
            if new.location == t.location, t.location > 0 { return NSRange(location: MarkdownEditing.endOfLine(before: t.location, in: view.string), length: 0) }
            if new.location > t.location, NSMaxRange(t) > new.location { return NSRange(location: NSMaxRange(t), length: 0) }
        }
        guard let end = endOfHiddenMark(at: new.location) else { return new }
        let start = (view.string as NSString).lineRange(for: new).location
        if old.length == 0, old.location == end, new.location == end - 1 {
            // Before the whole of a Windows line ending.
            return NSRange(location: start > 0 ? MarkdownEditing.endOfLine(before: start, in: view.string) : end, length: 0)
        }
        return NSRange(location: end, length: 0)
    }

    private func endOfHiddenMark(at location: Int) -> Int? {
        guard let storage = page.textStorage, location < storage.length else { return nil }
        let s = storage.string as NSString, line = s.lineRange(for: NSRange(location: location, length: 0))
        var i = line.location
        while i < NSMaxRange(line), s.character(at: i) == 32 || s.character(at: i) == 9 { i += 1 }
        guard i < NSMaxRange(line) else { return nil }
        var mark = NSRange()
        switch storage.attribute(.noteMark, at: i, longestEffectiveRange: &mark, in: line) as? NoteMark {
        case .bullet, .check: return location < NSMaxRange(mark) ? NSMaxRange(mark) : nil
        default: return nil
        }
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !isApplying, !page.hasMarkedText() else { return }
        // Moving the cursor ends a run of typing; typing itself moves it too, but the text has changed by then.
        let isTyping = page.textStorage?.length != text.utf16.count
        if !isTyping { history.close() }
        selectionMoved()
        if !isTyping { enterTable() }
    }

    /// Where the selection was before it last moved.
    @ObservationIgnored private var lastSelection = NSRange()

    /// The cursor never stops in a table's Markdown: it goes into the cell it's come to.
    private func enterTable() {
        guard let storage = page.textStorage else { return }
        let selection = page.selectedRange()
        showFound(selection)
        guard page.window?.firstResponder === page, !page.isTracking, isEditable else { return }
        // A command says just where to go on.
        if editSelection != nil { tables.open(at: selection) }
        else if selection.length == 0 { _ = tables.enter(selection.location, from: lastSelection.location, x: page.movingFrom) }
        else if !isFinding, let t = NoteTables.table(at: selection.location, in: storage)?.range, NSMaxRange(selection) < NSMaxRange(t) - 1 || selection.location > t.location { tables.open(at: selection) }
    }

    /// Lets what `body` selects be some words in a table's cell, as Find does.
    func finding(_ body: () -> Void) {
        let was = isFinding
        isFinding = true
        body()
        isFinding = was
    }

    /// The cell isn't pointed out any longer.
    func clearFound() {
        guard let found, !isFinding else { return }
        found.found = nil
        page.needsDisplay = true
    }

    private func showFound(_ selection: NSRange) {
        guard let storage = page.textStorage else { return }
        let (range, grid) = selection.length > 0 && isFinding ? NoteTables.table(at: selection.location, in: storage) ?? (NSRange(), nil) : (NSRange(), nil)
        if let old = found, old !== grid { old.found = nil; page.needsDisplay = true }
        found = grid
        guard let grid else { return }
        var t = grid.table
        t.start = range.location
        grid.found = t.cell(at: selection.location).place
        page.needsDisplay = true
    }

    @ObservationIgnored private weak var found: NoteGrid?

    /// The whole of the table a place in the text is in.
    func tableRange(at location: Int) -> NSRange? { page.textStorage.flatMap { NoteTables.table(at: location, in: $0)?.range } }

    private func selectionMoved() {
        showMarks()
        if files.selection != page.selectedRange() {
            // A cursor moving about changes nothing on an image.
            let shows = files.selection.length > 0 || page.selectedRange().length > 0
            files.selection = page.selectedRange()
            if shows { files.redraw() }
        }
        updateFormat()
        linking.moved()
    }

    func focusChanged(_ focused: Bool) {
        hasKeyboard = focused
        if !focused { linking.closeCompletion() }
        showMarks()
        focusMoved()
        // Coming back to the text after being in a cell goes back to the cell, unless it was a click that did it.
        if focused { Task { enterTable() } }
    }

    /// Later, because focus can move during a SwiftUI update.
    func focusMoved() {
        Task {
            let now = hasKeyboard || page.window?.firstResponder === page.cell
            if isFocused != now { isFocused = now }
        }
    }

    /// What's selected, in the text or in a cell.
    var selection: NSRange { tables.selection ?? page.selectedRange() }

    var isComposing: Bool { page.hasMarkedText() || tables.isComposing }

    /// Ends a word being composed as it stands.
    func finishComposing() {
        page.commitComposing()
        tables.settle()
        catchUp()
    }

    /// The same, and where a place in the text is after it.
    func settled(_ location: Int) -> Int {
        let key = keepPlace(NSRange(location: location, length: 0))
        defer { forgetPlace(key) }
        finishComposing()
        return place(key).location
    }

    /// How handwritten notes are shown, in every window and from now on.
    static func setPageMode(_ mode: PageMode) {
        PageMode.save(mode)
        for editor in open.allObjects { editor.show(mode) }
    }

    private func show(_ mode: PageMode) {
        guard mode != shows else { return }
        shows = mode
        page.layOutPage()
    }

    /// For what's about to happen in the text, when only the page is showing. That isn't choosing what to see from now on.
    func showText() { if shows == .page, note?.page != nil { show(.both) } }

    /// Opened again: as I chose, from its top if that isn't how it was left.
    func showAsChosen() {
        guard shows != PageMode.saved else { return }
        show(PageMode.saved)
        arrival = NoteArrival(place: .top)
    }

    /// Where some of the text is on the screen, in the page or in a cell.
    func screenRect(_ range: NSRange) -> NSRect {
        guard let from = tables.offset(of: range.location) else { return page.firstRect(forCharacterRange: range, actualRange: nil) }
        let to = range.length == 0 ? from : tables.offset(of: NSMaxRange(range)) ?? from
        return page.cell.firstRect(forCharacterRange: NSRange(location: from, length: max(0, to - from)), actualRange: nil)
    }

    // MARK: Styling

    /// The selection, when its lines should show their marks: while writing, on one line. Selecting across lines leaves the
    /// marks as they were, or the text would move under the pointer.
    private var active: NSRange? { hasKeyboard && isEditable ? activeLines : nil }

    private func showMarks() {
        guard let storage = page.textStorage else { return }
        let s = storage.string as NSString, selection = page.selectedRange()
        // The cursor is said to have moved before the text is said to have changed, and `typed` sees to the line it left.
        guard NSMaxRange(selection) <= s.length, page.hasMarkedText() || s.length == text.utf16.count else { return }
        var new: NSRange?
        if hasKeyboard, isEditable {
            var end = 0, contents = 0, start = 0
            s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: selection.location, length: 0))
            if NSMaxRange(selection) > contents, selection.length > 0 { return }
            // A selected image is just the image.
            if !isImage(selection) { new = NSRange(location: start, length: contents - start) }
        }
        guard new != activeLines else { return }
        let old = activeLines
        activeLines = new
        isApplying = true
        defer { isApplying = false }
        for line in [old, new].compactMap({ $0 }) where line.location <= s.length {
            let done = styler.style(storage, around: line, active: active)
            styleTables(storage, around: done)
            styleFiles(around: done)
        }
        page.typingAttributes = styler.base
    }

    private func lineOfCursor() -> NSRange? {
        let s = page.string as NSString, at = page.selectedRange().location
        guard hasKeyboard, isEditable, at <= s.length, !isImage(page.selectedRange()) else { return nil }
        var end = 0, contents = 0, start = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: at, length: 0))
        return NSRange(location: start, length: contents - start)
    }

    private func style(around range: NSRange) {
        guard let storage = page.textStorage else { return }
        let s = storage.string as NSString
        activeLines = lineOfCursor()
        // The line before too: Return leaves it, and its marks hide.
        let from = max(0, range.location - 1)
        let around = NSRange(location: from, length: min(s.length, NSMaxRange(range) + 1) - from)
        // A code fence restyles the whole note, so every table in it is set again.
        let done = styler.style(storage, around: around, active: active)
        styleTables(storage, around: NSUnionRange(done, around))
        styleFiles(around: NSUnionRange(done, around))
        if isNight { NightStyle.apply(to: storage, size: styler.size) }
        page.typingAttributes = styler.base
        page.marks.size = styler.size
    }

    func restyle() {
        guard let storage = page.textStorage else { return }
        activeLines = lineOfCursor()
        styler.style(storage, active: active)
        styleTables(storage, around: NSRange(location: 0, length: storage.length))
        styleFiles(around: NSRange(location: 0, length: storage.length))
        if isNight { NightStyle.apply(to: storage, size: styler.size) }
        page.marks.size = styler.size
        page.typingAttributes = styler.base
        page.insertionPointColor = .controlAccentColor
        page.title.setFont(size: styler.size * (isNight ? 1.9 : 1.65), italic: isNight, color: isNight ? .white : NSColor(Palette.ink))
        page.layOutPage()
        tables.look()
    }

    private func styleTables(_ storage: NSTextStorage, around range: NSRange, isGrid: Bool = false) {
        let room = page.textContainer?.size.width ?? 0
        NoteTables.style(storage, around: range, styler: styler, room: room > 0 ? room : NoteTextView.measure(styler.size), isNight: isNight, isGrid: isGrid,
                         writing: hasKeyboard && isEditable && page.selectedRange().length == 0 ? page.selectedRange().location : nil)
    }

    private func styleFiles(around range: NSRange) {
        guard let storage = page.textStorage else { return }
        NoteImages.style(storage, around: range, active: active, styler: styler, skipping: .noteTable, shape: files.shape)
    }

    /// The size of an image is known now.
    func restyleFiles() {
        let was = isApplying
        isApplying = true
        defer { isApplying = was }
        let anchor = firstLineShown()
        styleFiles(around: NSRange(location: 0, length: page.textStorage?.length ?? 0))
        if isNight, let storage = page.textStorage { NightStyle.apply(to: storage, size: styler.size) }
        if let anchor { scroll(to: anchor.character, offset: anchor.offset) }
    }

    private func isImage(_ range: NSRange) -> Bool {
        guard range.length > 0, let storage = page.textStorage, NSMaxRange(range) <= storage.length else { return false }
        return NoteImages.image(in: (storage.string as NSString).substring(with: range)) != nil && storage.attribute(.noteImage, at: range.location, effectiveRange: nil) != nil
    }

    /// Tables' columns and images fit the page.
    func pageWidthChanged() {
        files.room = page.textContainer?.size.width ?? 0
        guard let storage = page.textStorage else { return }
        if text.range(of: AttachmentLink.prefix, options: .caseInsensitive) != nil { restyleFiles() }
        guard text.contains("|") else { return }
        let was = isApplying
        isApplying = true
        defer { isApplying = was }
        styleTables(storage, around: NSRange(location: 0, length: storage.length))
        if isNight { NightStyle.apply(to: storage, size: styler.size) }
        tables.look()
    }

    /// View › Zoom In and Out.
    func zoomChanged() {
        guard styler.size != NoteZoom.size else { return }
        let anchor = firstLineShown()
        styler = NoteStyler(size: NoteZoom.size)
        restyle()
        if let anchor { scroll(to: anchor.character, offset: anchor.offset) }
    }

    static func zoomChanged() { for editor in open.allObjects { editor.zoomChanged() } }

    private func updateFormat() {
        let state = tables.place.flatMap { p in tables.grid.map { NoteCellState(place: p, rows: $0.table.rowCount, columns: $0.table.columns, alignment: $0.table.alignment(p.column)) } }
        if cell != state { cell = state }
        let s = page.string as NSString, selection = page.selectedRange()
        guard selection.location <= s.length else { return }
        var start = 0, end = 0, contents = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: selection.location, length: 0))
        let line = MarkdownLine(s.substring(with: NSRange(location: start, length: contents - start)))
        let now: MarkdownEditing.Block = switch line.kind {
        case .heading(1): .title
        case .heading(2): .heading
        case .heading: .subheading
        case .bullet: .bullet
        case .number: .number
        case .check: .check
        case .quote: .quote
        default: .body
        }
        // Written only when they change, since the menus are made again each time.
        if now != block { block = now }
        if line.isList != isInList { isInList = line.isList }
        if (selection.length > 0) != hasSelection { hasSelection.toggle() }
    }

    // MARK: Changing the text

    /// One edit from a key or a command, as a step in Undo.
    func apply(_ edit: TextEdit, name: String) {
        guard isEditable, !page.hasMarkedText() else { return }
        let wasInTable = tables.isOpen
        if name != NoteHistory.typing { history.close() }
        (editName, editSelection, edited) = (name, edit.selection, NSRange(location: edit.range.location, length: edit.text.utf16.count))
        defer { (editName, editSelection, edited) = (nil, nil, nil) }
        guard page.shouldChangeText(in: edit.range, replacementString: edit.text) else { return }
        page.textStorage?.replaceCharacters(in: edit.range, with: edit.text)
        page.didChangeText()
        if let selection = editSelection, NSMaxRange(selection) <= (page.textStorage?.length ?? 0) {
            page.setSelectedRange(selection)
            // The cell that's open has the keyboard, so the page doesn't take the cursor into it.
            if wasInTable, tableRange(at: selection.location) != nil { tables.open(at: selection) }
        }
        if name != NoteHistory.typing { history.close() }
    }

    func undo() { tables.settle(); if !page.hasMarkedText(), isEditable, let step = history.takeUndo() { replay(step.changes.reversed().map(\.reversed), selecting: step.before) } }
    func redo() { tables.settle(); if !page.hasMarkedText(), isEditable, let step = history.takeRedo() { replay(step.changes, selecting: step.after) } }

    private func replay(_ changes: [NoteHistory.Change], selecting selection: NSRange) {
        let base = text
        apply(changes.map { TextEdit($0.removedRange, $0.inserted) }, remote: false)
        text = String(decoding: Array(page.string.utf16), as: UTF16.self)
        session.edit(text: text, from: base)
        let length = page.textStorage?.length ?? 0, selection = NSMaxRange(selection) <= length ? selection : NSRange(location: length, length: 0)
        let wasInTable = tables.isOpen, isHere = wasInTable || page.window?.firstResponder === page
        tables.follow()
        if isHere, let t = tableRange(at: selection.location), selection.length < t.length - 1 { tables.open(at: selection) } else {
            if wasInTable { tables.close() }
            page.setSelectedRange(selection)
            if wasInTable { page.focusWhenReady() }
            page.scrollRangeToVisible(page.selectedRange())
        }
        if session.text != text { pull() }
        updateFormat()
    }

    /// What ⌘Z and ⇧⌘Z take, whatever has the keyboard in the note: the latest thing done, whether it was typing in the text or
    /// the title, or a step of the window's, such as moving the note.
    enum UndoPlace { case text, title, window }

    private var lost: UInt64 { max(history.lost, page.title.lost) }

    func nextUndo() -> (place: UndoPlace, title: String)? {
        let window = undoManager() ?? page.window?.undoManager, title = page.title.undo
        let all: [(UndoPlace, UInt64, String)] = [history.undos.last.map { (.text, $0.at, "Undo \($0.name)") }, title.canUndo ? (.title, UndoTimes.undo(title), title.undoMenuItemTitle) : nil,
                                                  window.flatMap { $0.canUndo ? (.window, UndoTimes.undo($0), $0.undoMenuItemTitle) : nil }].compactMap(\.self)
        // Typing that can't be undone any more, because its words were changed elsewhere, isn't passed over for something older.
        guard let last = all.max(by: { $0.1 < $1.1 }), last.1 >= lost else { return nil }
        return (last.0, last.2)
    }

    func nextRedo() -> (place: UndoPlace, title: String)? {
        let window = undoManager() ?? page.window?.undoManager, title = page.title.undo
        // Something new done since a step was taken back, wherever it was, means that one can't be done again.
        let made = max(history.made, lost, UndoTimes.made(title), UndoTimes.made(window))
        let all: [(place: UndoPlace, undone: UInt64, title: String)] = [
            history.redos.last.map { (.text, $0.undone, "Redo \($0.name)") }, title.canRedo ? (.title, UndoTimes.undone(title), title.redoMenuItemTitle) : nil,
            window.flatMap { $0.canRedo ? (.window, UndoTimes.undone($0), $0.redoMenuItemTitle) : nil },
        ].compactMap(\.self)
        return all.filter { $0.undone > made }.max { $0.undone < $1.undone }.map { ($0.place, $0.title) }
    }

    func undoLast() {
        switch nextUndo()?.place {
        case .text:
            showText()
            undo()
        case .title: page.title.undo.undo()
        case .window: (undoManager() ?? page.window?.undoManager)?.undo()
        case nil: break
        }
    }

    func redoNext() {
        switch nextRedo()?.place {
        case .text:
            showText()
            redo()
        case .title: page.title.undo.redo()
        case .window: (undoManager() ?? page.window?.undoManager)?.redo()
        case nil: break
        }
    }

    enum Command: Hashable {
        case block(MarkdownEditing.Block), bold, italic, strikethrough, code, link, indent, outdent, table, tick, tickAll(Bool), moveTicked, move(up: Bool)
    }

    static let paste = "Paste"

    // MARK: Images and files

    /// Keeps a place in the text while something is got ready for it.
    func keepPlace(_ range: NSRange) -> UUID {
        let key = UUID()
        places[key] = range
        return key
    }

    func place(_ key: UUID) -> NSRange { places[key] ?? page.selectedRange() }

    private func movePlaces(over change: NoteHistory.Change) {
        if !page.marks.tints.isEmpty {
            page.marks.tints = page.marks.tints.compactMap { t in
                let a = change.moved(t.range.location), b = change.moved(NSMaxRange(t.range))
                return b > a ? .init(range: NSRange(location: a, length: b - a), agent: t.agent) : nil
            }
        }
        review.textChanged()
        guard !places.isEmpty else { return }
        places = places.mapValues { r in
            // Something put in just before some words isn't part of them.
            if change.removed.isEmpty, change.location == r.location, r.length > 0 { return NSRange(location: r.location + change.inserted.utf16.count, length: r.length) }
            let a = change.moved(r.location), b = change.moved(NSMaxRange(r))
            // Words that were to be replaced have been written over since, and what's there now isn't to go.
            let isTouched = change.location < NSMaxRange(r) && change.location + change.removed.utf16.count > r.location || change.location > r.location && change.location < NSMaxRange(r)
            return NSRange(location: a, length: isTouched ? 0 : max(0, b - a))
        }
    }

    func forgetPlace(_ key: UUID) { places[key] = nil }

    /// Adds images and files where the cursor was or they were dropped, once they've been encrypted. Writing goes on
    /// meanwhile, and they still land in the right place.
    func add(_ items: [NoteFileItem], at range: NSRange, then done: @escaping () -> Void = {}) {
        guard isEditable, let store = files.store else { return done() }
        let key = keepPlace(range)
        // A new note left before its first image is ready isn't blank.
        session.opened()
        Task {
            defer {
                places[key] = nil
                session.close()
                done()
            }
            var made: [(markdown: String, isImage: Bool)] = [], why: String?
            for item in items {
                do { made.append(try await item.add(to: store, note: id)) } catch { why = error is NoteFileProblem ? "Folders can’t be added to a note." : (error as? AttachmentStore.Failure)?.description ?? "That couldn’t be added." }
            }
            // An input method's text isn't disturbed.
            while page.hasMarkedText() || tables.isComposing { try? await Task.sleep(for: .milliseconds(100)) }
            if page.string != text { typed() }
            if !made.isEmpty, note != nil {
                let isFiles = made.allSatisfy { !$0.isImage }
                if isFiles { insertWords(made.map(\.markdown).joined(separator: " "), at: place(key), name: made.count == 1 ? "Insert File" : "Insert Files") }
                else { insertLines(made.map(\.markdown).joined(separator: "\n"), at: place(key), name: made.count == 1 ? "Insert Image" : "Insert Images") }
                // The note may have been left while this was going on.
                if page.window == nil { flush() }
            }
            if let why { problem = why }
        }
    }

    /// Text with images in it, from this note or another, whose images become this one's too.
    func insert(text pasted: String, at range: NSRange) {
        catchUp()
        let mine = files.store?.adopt(pasted, into: id) ?? pasted
        if NoteImages.image(in: mine) != nil { insertLines(mine.trimmingCharacters(in: .whitespacesAndNewlines), at: range, name: Self.paste) }
        else { insertWords(mine, at: range, name: Self.paste) }
    }

    /// Formatted text from another app, as Markdown. False when its plain words are what's wanted, as inside code.
    func pasteRich(from pasteboard: NSPasteboard) -> Bool {
        catchUp()
        let at = page.selectedRange()
        guard isEditable, !MarkdownEditing.isLiteral(text, at: at.location) else { return false }
        let copied = pasteboard.copied, own = copied?.rich
        if let copied, own == nil {
            insert(text: copied.markdown, at: at)
            page.scrollRangeToVisible(page.selectedRange())
            return true
        }
        guard let rich = own ?? RichPaste.read(html: pasteboard.data(forType: .html), rtf: pasteboard.data(forType: .rtf)) else { return false }
        apply(besideTables(rich.insertion(into: text, at: at)), name: Self.paste)
        page.scrollRangeToVisible(page.selectedRange())
        return true
    }

    private func insertWords(_ new: String, at range: NSRange, name: String) {
        if tableRange(at: range.location) != nil { return insertLines(new, at: range, name: name) }
        let at = min(range.location, text.utf16.count), length = min(range.length, text.utf16.count - at)
        put(besideTables(TextEdit(NSRange(location: at, length: length), new, selection: NSRange(location: at + new.utf16.count, length: 0))), at: range, name: name)
    }

    /// The same, but kept from running into a table above or below it.
    private func besideTables(_ edit: TextEdit) -> TextEdit { MarkdownTable.protecting(tableText.mutableString, edit.range, edit.text, table: { tableRange(at: $0) }) ?? edit }

    /// On lines of their own, going on below.
    private func insertLines(_ new: String, at range: NSRange, name: String) {
        guard let t = tableRange(at: range.location) else { return put(lines(new, in: text, at: range), at: range, name: name) }
        // Under a table rather than in its Markdown.
        let end = t.location + (text as NSString).substring(with: t).trimmingCharacters(in: .newlines).utf16.count, wasInTable = tables.isOpen
        tables.close()
        apply(lines("\n" + new, in: text, at: NSRange(location: end, length: 0)), name: name)
        if wasInTable { page.focusWhenReady() }
    }

    private func lines(_ new: String, in text: String, at range: NSRange) -> TextEdit {
        let s = text as NSString, at = min(range.location, s.length), to = min(NSMaxRange(range), s.length)
        var start = 0, contents = 0, end = 0
        s.getLineStart(&start, end: nil, contentsEnd: nil, for: NSRange(location: at, length: 0))
        s.getLineStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: to, length: 0))
        let isBlank = s.substring(with: NSRange(location: start, length: at - start)).allSatisfy(\.isWhitespace)
        let lead = isBlank ? "" : "\n", from = isBlank ? start : at, tail = to < contents || end == contents ? "\n" : ""
        return TextEdit(NSRange(location: from, length: to - from), lead + new + tail, selection: NSRange(location: from + (lead + new).utf16.count + (tail.isEmpty ? end - contents : 1), length: 0))
    }

    /// The cursor follows what's put where it is; anywhere else, it stays with what's being written.
    private func put(_ edit: TextEdit, at range: NSRange, name: String) {
        let follows = page.selectedRange() == range
        apply(follows ? edit : TextEdit(edit.range, edit.text), name: name)
        if follows { page.scrollRangeToVisible(page.selectedRange()) }
    }

    /// Takes the selected image and its line away.
    func deleteSelectedImage() {
        finishComposing()
        guard let image = page.selectedImage else { return }
        apply(removing(image.range), name: "Delete Image")
    }

    private func removing(_ range: NSRange) -> TextEdit {
        let s = text as NSString, line = s.lineRange(for: range)
        // The last line goes with the break before it.
        guard NSMaxRange(line) == NSMaxRange(range), line.location > 0 else { return TextEdit(line, "", selection: NSRange(location: line.location, length: 0)) }
        let before = s.rangeOfComposedCharacterSequence(at: line.location - 1)
        return TextEdit(NSRange(location: before.location, length: NSMaxRange(line) - before.location), "", selection: NSRange(location: before.location, length: 0))
    }

    /// An image or a file dragged to another place in its own note, as one step in Undo.
    func move(_ id: UUID, to location: Int) {
        guard let spot = page.spot(of: id) else { return }
        let location = tableRange(at: location).map(NSMaxRange) ?? location
        let s = text as NSString, range = spot.isImage ? spot.range : page.linkRange(spot), markdown = s.substring(with: range)
        let whole = spot.isImage ? s.lineRange(for: range) : range
        guard location < whole.location || location > NSMaxRange(whole) else { return }
        let out = spot.isImage ? removing(range) : TextEdit(range, "")
        let without = s.replacingCharacters(in: out.range, with: out.text)
        let to = NoteHistory.Change(location: out.range.location, removed: s.substring(with: out.range), inserted: out.text).moved(location)
        let back = spot.isImage ? lines(markdown, in: without, at: NSRange(location: to, length: 0)) : TextEdit(NSRange(location: to, length: 0), markdown, selection: NSRange(location: to + markdown.utf16.count, length: 0))
        guard let change = NoteHistory.Change(from: text, to: (without as NSString).replacingCharacters(in: back.range, with: back.text)) else { return }
        apply(TextEdit(change.removedRange, change.inserted, selection: back.selection), name: spot.isImage ? "Move Image" : "Move File")
    }

    /// File › Insert Image… and Insert File….
    func choose(images: Bool) {
        guard isEditable, let window = page.window else { return }
        showText()
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        if images { panel.allowedContentTypes = [.image] }
        panel.prompt = "Insert"
        let key = keepPlace(page.selectedRange())
        panel.beginSheetModal(for: window) { [weak self] response in
            guard let self else { return }
            let at = place(key)
            places[key] = nil
            if response == .OK { add(panel.urls.map(NoteFileItem.file), at: at) }
        }
    }

    /// The Format menu, the toolbar and their shortcuts.
    func perform(_ command: Command) {
        guard isEditable, !page.hasMarkedText() else { return }
        showText()
        catchUp()
        if command == .link { return linking.edit() }
        if command == .table { return insertTable() }
        if tables.isOpen { return page.cell.perform(command) }
        let selection = page.selectedRange()
        let (edit, name): (TextEdit?, String) = switch command {
        case .block(let b): (MarkdownEditing.toggle(b, text, selection), Self.name(b))
        case .bold: (MarkdownEditing.wrap("**", text, selection), "Bold")
        case .italic: (MarkdownEditing.wrap("*", text, selection), "Italic")
        case .strikethrough: (MarkdownEditing.wrap("~~", text, selection), "Strikethrough")
        case .code: (MarkdownEditing.wrap("`", text, selection), "Code")
        case .link: (nil, "")
        case .indent: (MarkdownEditing.indent(text, selection, by: 1), "Indent")
        case .outdent: (MarkdownEditing.indent(text, selection, by: -1), "Outdent")
        case .table: (nil, "")
        case .tick: (MarkdownEditing.tick(text, selection), "Check Item")
        case .tickAll(let done): (MarkdownEditing.tickAll(done, text, selection), done ? "Check All" : "Uncheck All")
        case .moveTicked: (MarkdownEditing.moveTickedDown(text, selection), "Move Checked to Bottom")
        case .move(let up): (MarkdownEditing.move(text, selection, up: up), up ? "Move Up" : "Move Down")
        }
        if let edit { apply(edit, name: name) }
        // A line moved into a table has gone on in a cell.
        if !tables.isOpen { page.focusWhenReady() }
        page.scrollRangeToVisible(page.selectedRange())
    }

    static func name(_ b: MarkdownEditing.Block) -> String {
        switch b {
        case .body: "Body"
        case .title: "Title"
        case .heading: "Heading"
        case .subheading: "Subheading"
        case .bullet: "Bulleted List"
        case .number: "Numbered List"
        case .check: "Checklist"
        case .quote: "Quote"
        }
    }

    /// An empty table below the line the cursor is on, or below the table it's in, ready to be written in.
    private func insertTable() {
        tables.close()
        guard let (edit, start) = MarkdownTable.inserting(in: text, at: page.selectedRange()) else { return NSSound.beep() }
        apply(edit, name: "Insert Table")
        tables.open(MarkdownTable.Place(0, 0), at: start, .start)
    }

    /// Ticks or unticks a box, leaving the cursor where it was.
    func tick(at character: Int) {
        let character = settled(character)
        guard let edit = MarkdownEditing.toggleCheck(text, at: character) else { return }
        let selection = page.selectedRange()
        let done = edit.text == "x"
        page.animateTick(at: character)
        apply(TextEdit(edit.range, edit.text, selection: selection), name: done ? "Check Item" : "Uncheck Item")
    }

    /// The edit ⌫ makes just after a list's mark: out a level, or no longer a list.
    func removingMark(at location: Int) -> TextEdit? {
        catchUp()
        let s = text as NSString
        guard location > 0, location <= s.length else { return nil }
        var start = 0, end = 0, contents = 0
        s.getLineStart(&start, end: &end, contentsEnd: &contents, for: NSRange(location: location, length: 0))
        let line = MarkdownLine(s.substring(with: NSRange(location: start, length: contents - start)))
        guard line.isList, location == start + line.prefix, !MarkdownEditing.isInCode(text, at: location) else { return nil }
        if line.indent > 0 { return MarkdownEditing.indent(text, NSRange(location: location, length: 0), by: -1) }
        return TextEdit(NSRange(location: start, length: line.prefix), "", selection: NSRange(location: start, length: 0))
    }

    /// The banner's Keep Mine: my version of the text goes back, as a step Undo can take back.
    func keepMine() {
        page.commitComposing()
        tables.settle()
        if page.string != text { typed() }
        session.keepMine()
        replace(with: session.text, name: "Keep Mine")
    }

    /// An earlier version, or one set aside, in place of the text: one step, which Undo takes back. Returns whether it is now.
    func use(_ version: String) -> Bool {
        guard isEditable else { return false }
        showText()
        page.commitComposing()
        tables.settle()
        takeIn()
        // Still composing, the page can't be written in.
        guard !page.hasMarkedText() else { return false }
        let base = text
        replace(with: version, name: HistoryWords.use)
        session.edit(text: text, from: base)
        session.save()
        if session.text != text { pull() }
        updateFormat()
        return true
    }

    /// Only the lines that differ, so the rest stays where it is on screen.
    private func replace(with new: String, name: String) {
        let before = page.selectedRange(), edits = TextEdit.edits(from: text, to: new)
        let changes = edits.map { NoteHistory.Change(location: $0.range.location, removed: (text as NSString).substring(with: $0.range), inserted: $0.text) }
        apply(edits, remote: false)
        text = new
        tables.follow()
        history.record(changes, name: name, before: before, after: page.selectedRange())
        history.close()
    }

    // MARK: Tables

    /// One edit from a cell. The page isn't where the keyboard is, so this doesn't go through its own typing.
    func applyFromTable(_ edit: TextEdit, name: String, selecting location: Int) {
        guard isEditable, let storage = page.textStorage else { return }
        if name != NoteHistory.typing { history.close() }
        (editName, editSelection) = (name, NSRange(location: location, length: 0))
        cellEdit = NoteHistory.Change(location: edit.range.location, removed: storage.mutableString.substring(with: edit.range), inserted: edit.text)
        defer { (editName, editSelection, cellEdit) = (nil, nil, nil) }
        selectionBefore = page.selectedRange()
        isApplying = true
        storage.replaceCharacters(in: edit.range, with: edit.text)
        page.setSelectedRange(NSRange(location: min(location, storage.length), length: 0))
        isApplying = false
        typed()
        if name != NoteHistory.typing { history.close() }
        page.needsDisplay = true
    }

    /// What's done next is a step of its own.
    func endTyping() { history.close() }

    func tableCursorMoved(to location: Int, byTyping: Bool) {
        if !byTyping { history.close() }
        isApplying = true
        page.setSelectedRange(NSRange(location: min(location, page.textStorage?.length ?? 0), length: 0))
        isApplying = false
        lastSelection = page.selectedRange()
        updateFormat()
        linking.moved()
    }

    func restyleTable(at location: Int) {
        guard let storage = page.textStorage else { return }
        styleTables(storage, around: NSRange(location: min(location, storage.length), length: 0), isGrid: tableRange(at: location) != nil)
        page.needsDisplay = true
    }

    func tableClosed() { updateFormat() }

    // MARK: Focus and to-dos

    func focusText(atStart: Bool = false) {
        showText()
        if atStart {
            // There's no other way to write above a table that a note starts with.
            if isEditable, tableRange(at: 0) != nil { apply(TextEdit(NSRange(location: 0, length: 0), "\n", selection: NSRange(location: 0, length: 0)), name: NoteHistory.typing) }
            page.setSelectedRange(NSRange(location: 0, length: 0))
        }
        page.focusWhenReady()
    }

    /// Where writing starts: the title of a new note, otherwise the text.
    func focus() {
        guard session.title.isEmpty, session.text.isEmpty, isEditable else {
            // Opening one isn't writing in it.
            if !page.hidesText { focusText() }
            return
        }
        page.title.focusAtEnd()
    }

    func showFind() {
        showText()
        page.focusWhenReady()
        page.find(.showFindInterface)
    }

    /// A to-do from the selected words, in the note's list or else the Inbox, linked to the note. Several lines make several.
    @discardableResult
    func newTodoFromSelection() -> [UUID] {
        let selected = page.selectedRange()
        guard selected.length > 0, let note else { return [] }
        let titles = (page.string as NSString).substring(with: selected).split(whereSeparator: \.isNewline)
            .compactMap { Note.plainText(String($0)) }
        guard !titles.isEmpty else { return [] }
        let place: TodoPlacement = note.project.map { .project($0) } ?? note.area.map { .area($0) } ?? .inbox, undo = undoManager()
        undo?.beginUndoGrouping()
        defer { undo?.endUndoGrouping(); undo?.setActionName(titles.count == 1 ? "New To-Do" : "New To-Dos") }
        return titles.compactMap { title in
            guard let id = library.addTodo(title, at: place, undo: undo) else { return nil }
            library.link(RecordRef(.todo, id), to: session.ref, undo: undo)
            return id
        }
    }
}

/// Which cell of a table is being written in, and what the menus need to know of it.
struct NoteCellState: Equatable {
    var place: MarkdownTable.Place
    var rows: Int, columns: Int
    var alignment: MarkdownTable.Alignment
}

/// Says when the find bar opens and closes, however that happens.
final class NoteScrollView: NSScrollView {
    var onFindBar: (Bool) -> Void = { _ in }
    var onScroll: () -> Void = {}
    override func scrollWheel(with event: NSEvent) {
        onScroll()
        super.scrollWheel(with: event)
    }
    override var isFindBarVisible: Bool { didSet { if isFindBarVisible != oldValue { onFindBar(isFindBarVisible) } } }
}

/// The size notes are shown at, kept for every note.
enum NoteZoom {
    static let key = "note.zoom"
    static let normal: CGFloat = 17
    private static let steps: [CGFloat] = [12, 13, 14, 15, 16, 17, 19, 21, 24, 28, 34]

    static var size: CGFloat {
        let saved = UserDefaults.standard.double(forKey: key)
        return steps.contains(saved) ? saved : normal
    }

    static func canStep(_ by: Int) -> Bool { steps.firstIndex(of: size).map { steps.indices.contains($0 + by) } ?? false }

    static func step(_ by: Int) {
        guard canStep(by), let i = steps.firstIndex(of: size) else { return }
        set(steps[i + by])
    }

    static func set(_ size: CGFloat) {
        UserDefaults.standard.set(Double(size), forKey: key)
        NoteEditor.zoomChanged()
    }
}

/// The journal's own look, over the ordinary styling: lavender type, and headings in the interface's face.
enum NightStyle {
    static let background = Color(hex: 0x17151F)
    static let text = Color(hex: 0xC9C5D6)
    static let quiet = Color(hex: 0xA5A0B8)

    static func apply(to storage: NSTextStorage, size: CGFloat) {
        let whole = NSRange(location: 0, length: storage.length), ink = NSColor(Palette.ink)
        storage.beginEditing()
        defer { storage.endEditing() }
        storage.enumerateAttribute(.foregroundColor, in: whole) { value, range, _ in
            if value as? NSColor == ink { storage.addAttribute(.foregroundColor, value: NSColor(text), range: range) }
        }
        let s = storage.string as NSString
        s.enumerateSubstrings(in: whole, options: .byLines) { line, range, _, _ in
            guard let line else { return }
            let kind = MarkdownLine(line)
            guard case .heading(let n) = kind.kind else { return }
            let words = NSRange(location: range.location + kind.prefix, length: range.length - kind.prefix)
            storage.addAttributes([.font: NSFont.systemFont(ofSize: size * (n == 1 ? 1.15 : 0.94), weight: .semibold), .foregroundColor: NSColor.white], range: words)
        }
    }
}
