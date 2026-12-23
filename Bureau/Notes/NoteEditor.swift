import BureauCore
import BureauKit
import Observation
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The open note's editor: keeps its text view and its `NoteSession` the same, styles what's typed, and does what the keys, the
/// format bar and the menus ask. A window keeps one for as long as its note is open, however the views around it change.
@Observable
final class NoteEditor: NSObject {
    @ObservationIgnored let session: NoteSession
    let isReadOnly: Bool
    /// Whether the text or the title has the keyboard.
    private(set) var isEditing = false
    /// Whether the text itself has it, for what only the text can be given.
    private(set) var isInText = false
    /// The title has scrolled out of sight.
    private(set) var isScrolled = false

    @ObservationIgnored let view = NoteTextView()
    @ObservationIgnored let bar = NoteFormatBar()
    @ObservationIgnored private(set) lazy var page = NotePage(editor: self)
    /// Opens a link someone tapped.
    @ObservationIgnored var openLink: (String) -> Void = { _ in }

    /// Set as the note opens.
    @ObservationIgnored var linker: NoteLinker?

    @ObservationIgnored private var styler: NoteStyler
    /// The text view's text as it was last handed to the session: behind only while a word is being composed.
    @ObservationIgnored private var synced = ""
    /// The title's, likewise.
    @ObservationIgnored private var syncedTitle = ""
    /// What Undo takes back: only what was done here.
    @ObservationIgnored private(set) var steps = NoteHistory()
    /// The selection before what's being typed.
    @ObservationIgnored private var settled = NSRange()
    @ObservationIgnored private var lastTyped = Date.distantPast
    /// Where the text changed since it was last styled.
    @ObservationIgnored private var edited: NSRange?
    /// The lines showing their Markdown.
    @ObservationIgnored private var active: NSRange?
    @ObservationIgnored private var lastCaret = 0
    /// An edit made here, not by typing.
    @ObservationIgnored private var isApplying = false
    @ObservationIgnored private var isClosed = false

    /// The images and files in notes. nil only when their folder can't be opened.
    @ObservationIgnored var files: AttachmentStore? { didSet { if files !== oldValue { filesChanged() } } }
    /// How many images are still being read.
    var adding = 0
    @ObservationIgnored var picker: NotePicker?
    /// Its revisions, once History has been opened, and whether it's open now.
    private(set) var history: NoteHistoryModel?
    var showsHistory = false
    @ObservationIgnored private var attachments: [UUID: Attachment] = [:]
    /// Shown in the note, but not here yet: their records come with a sync of their own.
    @ObservationIgnored private var missing: Set<UUID> = []
    @ObservationIgnored private var spots: [Weak<NoteSpot>] = []
    private struct Weak<T: AnyObject> { weak var value: T? }

    var id: UUID { session.id }

    init(_ session: NoteSession, isJournal: Bool) {
        self.session = session
        session.opened()
        isReadOnly = isJournal
        styler = NoteStyler(size: Self.size(view.traitCollection))
        super.init()
        view.headerIsAbove = isJournal
        view.isEditable = !isJournal
        view.title.isEditable = !isJournal
        if isJournal {
            // The journal is read at night, whatever the rest of Bureau looks like.
            for v in [view, bar] { v.overrideUserInterfaceStyle = .dark }
            view.isSelectable = true
        }
        view.title.text = session.title
        view.text = session.text
        (synced, syncedTitle) = (session.text, session.title)
        settled = view.selectedRange
        restyle()
        view.delegate = self
        view.title.delegate = self
        view.textStorage.delegate = self
        view.undo.editor = self
        session.beforeSaving(self) { [weak self] in self?.finishComposing() }
        view.onTab = { [weak self] in self?.tab($0) }
        view.choosesWithKeys = { [weak self] in self?.linker?.takesKeys ?? false }
        view.onChoose = { [weak self] in if let n = $0 { self?.linker?.move(by: n) } else { self?.linker?.closeCompletion() } }
        view.onWrap = { [weak self] in self?.format(.wrap($0)) }
        view.onPasteLink = { [weak self] in self?.pasteLink($0) ?? false }
        view.onPaste = { [weak self] in self?.paste(isPlain: $0) ?? false }
        view.title.onTab = { [weak self] in
            guard let self else { return }
            page.focus(view)
        }
        view.onReturn = { [weak self] in self?.newline($0) ?? false }
        view.onDeleteMark = { [weak self] in self?.deleteMark($0) ?? false }
        // After the event that did it: the text view may be halfway through putting the word in.
        view.onComposed = { [weak self] in Task { self?.composed() } }
        view.title.onComposed = { [weak self] in Task { self?.titleTyped() } }
        view.onTick = { [weak self] in self?.toggleCheck(at: $0) }
        view.onOpen = { [weak self] in self?.follow($0) }
        view.onWidth = { [weak self] in self?.setTables(); self?.setPictures() }
        view.shape = { [weak self] in self?.shape($0) ?? .zero }
        view.pictureSource = { [weak self] in self?.files }
        view.pictureMenu = { [weak self] in self?.menu(for: $0) }
        view.onOpenPicture = { [weak self] in self?.open($0, onStatus: $1) }
        view.onPasteFiles = { [weak self] in self?.pasteFiles() ?? false }
        view.textDropDelegate = self
        view.pasteConfiguration = isJournal ? nil : UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.text, .url, .image, .item].map(\.identifier))
        view.onDeleteAtStart = { [weak self] in self?.view.title.becomeFirstResponder() }
        bar.perform = { [weak self] in self?.format($0) }
        bar.hide = { [weak self] in self?.stopEditing() }
        bar.add = { [weak self] in self?.pick($0) }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        page.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: NotePage, _) in self?.restyle() }
        observe()
    }

    private static func size(_ traits: UITraitCollection) -> CGFloat {
        UIFontMetrics(forTextStyle: .body).scaledValue(for: 17, compatibleWith: traits)
    }

    // MARK: With the session

    /// Takes in every change to the session, including those made in another window.
    private func observe() {
        withObservationTracking {
            _ = (session.text, session.title)
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, !self.isClosed else { return }
                self.pull()
                self.observe()
            }
        }
    }

    /// Shows what's new in the session as small edits, so the cursor, the scroll position and undo stay good. Not while a word is
    /// being composed, which it would end: `typed` comes back to it.
    func pull() {
        titleTyped()
        if view.title.markedTextRange == nil, view.title.text != session.title {
            let caret = view.title.selectedRange
            view.title.text = session.title
            syncedTitle = session.title
            // The text view's own steps would replay on a title that's no longer there.
            view.title.undoManager?.removeAllActions()
            view.title.selectedRange = NSRange(location: min(caret.location, session.title.utf16.count), length: 0)
            titleChanged()
        }
        guard view.markedTextRange == nil else { return }
        // Typed since, in this same moment, such as a word that was just composed: that goes in first, merged.
        guard view.text.utf16.elementsEqual(synced.utf16) else { return typed() }
        let new = session.text
        defer { synced = new }
        // Not `!=`, to which two ways to write an accent are the same.
        guard !view.text.utf16.elementsEqual(new.utf16) else { return }
        let edits = TextEdit.edits(from: view.text, to: new), selection = view.selectedRange, anchor = anchor()
        func moved(_ p: Int) -> Int { edits.reduce(p) { Self.moved($0, by: $1) } }
        for change in put(edits) { steps.rebase(over: change) }
        view.undo.changed()
        let start = moved(selection.location), end = moved(NSMaxRange(selection))
        view.selectedRange = NSRange(location: start, length: max(0, end - start))
        lastCaret = start
        settled = view.selectedRange
        active = active.map { NSRange(location: moved($0.location), length: 0) }
        styleEdited()
        if let anchor { restore(anchor, at: moved(anchor.location)) }
        linker?.moved()
    }

    /// Where a place in the text goes when an edit is made. One right at an insertion stays before it.
    static func moved(_ r: NSRange, by e: TextEdit) -> NSRange {
        let start = moved(r.location, by: e)
        return NSRange(location: start, length: max(0, moved(NSMaxRange(r), by: e) - start))
    }

    static func moved(_ p: Int, by e: TextEdit) -> Int {
        let n = e.text.utf16.count
        if p <= e.range.location { return p }
        if p >= NSMaxRange(e.range) { return p + n - e.range.length }
        return e.range.location + min(n, p - e.range.location)
    }

    private struct Anchor { var location: Int; var y: CGFloat }

    /// The first line in sight, to keep it where it is. nil at the top, where there's nothing above to move it.
    private func anchor() -> Anchor? {
        guard view.window != nil, view.contentOffset.y > -view.contentInset.top + 1 else { return nil }
        let top = CGPoint(x: view.textContainerInset.left + 1, y: view.contentOffset.y + view.contentInset.top)
        guard top.y > view.textContainerInset.top, let p = view.closestPosition(to: top) else { return nil }
        return Anchor(location: view.offset(from: view.beginningOfDocument, to: p), y: view.caretRect(for: p).minY - view.contentOffset.y)
    }

    private func restore(_ anchor: Anchor, at location: Int) {
        view.layoutIfNeeded()
        guard let p = view.position(from: view.beginningOfDocument, offset: location) else { return }
        let y = view.caretRect(for: p).minY - anchor.y
        guard y.isFinite else { return }
        let end = max(-view.contentInset.top, view.contentSize.height + view.contentInset.bottom - view.bounds.height)
        view.contentOffset.y = min(max(y, -view.contentInset.top), end)
    }

    /// Puts replacements in the text, in the order given, and returns what each changed.
    private func put(_ edits: [TextEdit]) -> [NoteHistory.Change] {
        isApplying = true
        defer { isApplying = false }
        return edits.compactMap { e in
            guard NSMaxRange(e.range) <= view.textStorage.length, let r = view.textRange(e.range) else { return nil }
            let old = view.textStorage.mutableString.substring(with: e.range)
            view.replace(r, withText: e.text)
            return NoteHistory.Change(location: e.range.location, removed: old, inserted: e.text)
        }
    }

    /// The text changed, by typing or by an edit here. Half a word being composed isn't handed over: it would be saved and sent.
    private func typed(_ name: String = NoteHistory.typing) {
        view.placeholder.isHidden = !view.text.isEmpty
        guard view.markedTextRange == nil else { return }
        var new: String = view.text
        let base = synced
        // Composing that was given up changes nothing, and what arrived meanwhile can go in.
        guard let change = NoteHistory.Change(from: base, to: new) else {
            styleEdited()
            return pull()
        }
        // A list's numbers follow its items, as part of the same step.
        let numbers = MarkdownEditing.renumbering(from: base, to: new, change: change.removedRange, length: change.inserted.utf16.count,
                                                  isCommand: ![NoteHistory.typing, Self.paste].contains(name), isPaste: name == Self.paste)
        var changes = [change]
        if !numbers.isEmpty {
            let selection = numbers.reduce(view.selectedRange) { Self.moved($0, by: $1) }
            changes += put(numbers)
            selectApplied(selection)
            lastCaret = selection.location
            new = view.text
        }
        styleEdited()
        if name != NoteHistory.typing || Date().timeIntervalSince(lastTyped) > 4 { steps.close() }
        lastTyped = Date()
        steps.record(changes, name: name, before: settled, after: view.selectedRange)
        if name != NoteHistory.typing { steps.close() }
        (synced, settled) = (new, view.selectedRange)
        view.undo.changed()
        session.edit(text: new, from: base)
        if session.text != new { pull() }
        linker?.typed(name == NoteHistory.typing && change.removed.isEmpty ? change.inserted : nil)
    }

    /// A word that was being composed is done. Accepting it as it stands changes no text, so nothing else says so.
    private func composed() {
        guard view.markedTextRange == nil, !isApplying, edited != nil || view.text != session.text else { return }
        typed()
        activate()
    }

    /// Hands over the title, unless it's as it was: then a change from elsewhere that came meanwhile stands.
    private func titleTyped() {
        guard view.title.markedTextRange == nil, view.title.text != syncedTitle else { return }
        syncedTitle = view.title.text
        session.edit(title: syncedTitle)
    }

    /// Ends a word being composed as it stands, so what's saved has all that was typed: the app may not come back.
    func finishComposing() {
        if view.title.markedTextRange != nil { view.title.unmarkText() }
        titleTyped()
        if view.markedTextRange != nil { view.unmarkText() }
        // Also a word that was just accepted, which `composed` hasn't got to.
        if !isApplying, !view.text.utf16.elementsEqual(synced.utf16) { typed() }
    }

    // MARK: Undo

    func undo() {
        finishComposing()
        if !isReadOnly, let step = steps.takeUndo() { replay(step.changes.reversed().map(\.reversed), selecting: step.before) }
    }

    func redo() {
        finishComposing()
        if !isReadOnly, let step = steps.takeRedo() { replay(step.changes, selecting: step.after) }
    }

    private func replay(_ changes: [NoteHistory.Change], selecting selection: NSRange) {
        _ = put(changes.map { TextEdit($0.removedRange, $0.inserted) })
        let length = view.textStorage.length
        view.selectedRange = NSMaxRange(selection) <= length ? selection : NSRange(location: length, length: 0)
        view.placeholder.isHidden = length > 0
        styleEdited()
        let base = synced
        synced = view.text
        (settled, lastCaret) = (view.selectedRange, view.selectedRange.location)
        session.edit(text: synced, from: base)
        if session.text != synced { pull() }
        if view.isFirstResponder { page.revealCaret() }
    }

    /// Puts another text in place of this one, as one step to undo.
    private func replace(with text: String, name: String) {
        let edits = TextEdit.edits(from: view.text, to: text), before = view.selectedRange
        guard !edits.isEmpty else { return }
        steps.record(put(edits), name: name, before: before, after: view.selectedRange)
        steps.close()
        styleEdited()
        view.placeholder.isHidden = !text.isEmpty
        (synced, settled) = (view.text, view.selectedRange)
        view.undo.changed()
    }

    /// Puts back what I'd typed over the version that's showing.
    func keepMine() {
        finishComposing()
        pull()
        session.keepMine()
        replace(with: session.text, name: "Keep Mine")
        pull()
    }

    func showHistory(_ library: Library, _ source: (any RevisionSource)?) {
        // One that failed starts again, with the connection as it is now.
        let isBroken = if case .failed? = history?.phase { true } else { history?.items.isEmpty ?? true }
        if isBroken { history = NoteHistoryModel(note: id, library: library, source: source) }
        // What was just typed is part of what's compared.
        session.save()
        withAnimation(Motion.rows(reduce: UIAccessibility.isReduceMotionEnabled)) { showsHistory = true }
    }

    /// An earlier or set-aside version in place of the text: an edit like any other, so Undo takes it back.
    func use(_ text: String) {
        guard !isReadOnly else { return }
        finishComposing()
        pull()
        session.edit(text: text)
        replace(with: text, name: "Use This Version")
        session.save()
        pull()
    }

    /// Saves, and takes a blank note away. The page stays as it is while it leaves the screen.
    func close() {
        guard !isClosed else { return }
        finishComposing()
        isClosed = true
        stopEditing()
        if adding == 0 { session.close() }
    }

    /// An image has been read. If I've left the note since, it was kept open for this: a new one would have gone as blank.
    func finishedAdding() {
        adding -= 1
        if adding == 0, isClosed { session.close() }
    }

    // MARK: Styling

    private func restyle() {
        let size = Self.size(view.traitCollection)
        if size != styler.size { styler = NoteStyler(size: size) }
        view.bodySize = size
        view.title.style(isJournal: isReadOnly)
        view.placeholder.font = styler.body
        view.placeholder.text = isReadOnly ? "" : "Write something"
        view.placeholder.isHidden = !view.text.isEmpty
        titleChanged()
        guard view.markedTextRange == nil else { return }
        edited = nil
        active = activeLines
        style(nil)
        view.typingAttributes = styler.base
        view.setNeedsLayout()
    }

    /// Styles some lines, or all of them, and sets again the tables they're in.
    private func style(_ range: NSRange?) {
        let done = styler.style(view.textStorage, around: range, active: view.isFirstResponder ? view.selectedRange : nil)
        // From the line before too, whose table may just have lost this row.
        let from = max(0, done.location - 1)
        setTables(around: NSRange(location: from, length: NSMaxRange(done) - from))
        setPictures(around: done)
    }

    /// Makes room for the images in the note, each its own size at once, whether or not it's here yet.
    private func setPictures(around range: NSRange? = nil) {
        let storage = view.textStorage
        guard view.room > 0, view.markedTextRange == nil else { return }
        NoteImages.style(storage, around: range ?? NSRange(location: 0, length: storage.length), active: view.isFirstResponder ? view.selectedRange : nil, styler: styler, skipping: .noteTable) { shape($0) }
        wrapPictureWords(range)
        view.setNeedsLayout()
    }

    /// On the cursor's line the Markdown under an image is wider than a phone, and `NoteImages` has it all on one line, whose end
    /// nobody could see. Here the image's room is over the whole paragraph instead of its first line, so the words can wrap.
    private func wrapPictureWords(_ range: NSRange?) {
        let storage = view.textStorage, all = NSRange(location: 0, length: storage.length)
        guard let line = activeLines, line.length > 0, NSIntersectionRange(range ?? all, line).length > 0 || range?.length == 0 else { return }
        storage.enumerateAttribute(.noteImage, in: line) { value, r, _ in
            guard let picture = value as? NoteImage else { return }
            let whole = storage.mutableString.lineRange(for: r), p = NSMutableParagraphStyle()
            p.lineBreakMode = .byCharWrapping
            storage.addAttributes([.paragraphStyle: p, .noteImageRoom: shape(picture.id).height + 2 * NoteImages.margin(styler.size)], range: whole)
        }
    }

    private func shape(_ id: UUID) -> CGSize {
        // Asked for on every frame, so what isn't here is looked for again only after a sync.
        if attachments[id] == nil, !missing.contains(id) {
            attachments[id] = files?.attachment(id)
            if attachments[id] == nil { missing.insert(id) }
        }
        return NoteImages.size(width: attachments[id]?.width, height: attachments[id]?.height, room: view.room)
    }

    private func filesChanged() {
        (attachments, missing) = ([:], [])
        setPictures()
    }

    /// Something synced: the records of images that weren't here may have come.
    func syncChanged() {
        let found = missing.filter { files?.attachment($0) != nil }
        if !found.isEmpty {
            missing.subtract(found)
            setPictures()
        }
        view.retryPictures()
    }

    /// A place in the text to come back to.
    func spot(_ location: Int, isStart: Bool = false) -> NoteSpot {
        let spot = NoteSpot(location, isStart: isStart)
        spots = spots.filter { $0.value != nil } + [Weak(value: spot)]
        return spot
    }

    /// Sets tables in columns to fit the page. Without a range, all of them, as when the page's width changes.
    private func setTables(around range: NSRange? = nil) {
        let storage = view.textStorage, room = view.room, size = styler.size, selection = view.isFirstResponder ? view.selectedRange : nil
        // Even an edit that changes nothing has the text laid out again.
        guard room > 0, view.markedTextRange == nil, storage.mutableString.range(of: "|", options: .literal).location != NSNotFound else { return }
        NoteTables.style(storage, around: range ?? NSRange(location: 0, length: storage.length), active: selection, styler: styler, room: room) {
            NoteTableRow.set($0, $1, active: selection, size: size, room: room)
        }
    }

    private var activeLines: NSRange? {
        guard view.isFirstResponder else { return nil }
        let s = view.textStorage.mutableString, r = view.selectedRange
        return NSMaxRange(r) <= s.length ? s.lineRange(for: r) : nil
    }

    private func styleEdited() {
        let new = activeLines, storage = view.textStorage
        if let edited {
            style(edited)
            // The line that was active too, unless that did it. Not what's between them, which can be most of a long note.
            let done = storage.mutableString.lineRange(for: NSIntersectionRange(edited, NSRange(location: 0, length: storage.length)))
            if let old = active, !NSLocationInRange(old.location, done) { style(NSRange(location: old.location, length: 0)) }
        }
        edited = nil
        active = new
        view.typingAttributes = styler.base
        showKind()
        view.setNeedsLayout()
    }

    /// The Markdown shows on the cursor's line and hides on the one it left.
    private func activate() {
        guard view.markedTextRange == nil, edited == nil else { return }
        let new = activeLines
        if new != active {
            let old = active
            active = new
            for r in [old, new].compactMap(\.self) { style(r) }
            view.typingAttributes = styler.base
            view.setNeedsLayout()
        }
        showKind()
    }

    /// Lights the format bar's button for the kind of line the cursor is on.
    private func showKind() { bar.show(line(at: view.selectedRange.location).line.kind) }

    private func titleChanged() {
        view.title.placeholder.isHidden = !view.title.text.isEmpty || isReadOnly
        view.setNeedsLayout()
    }

    // MARK: Editing

    /// Puts the cursor in the title of a new note, or else in the text.
    func startEditing() {
        guard !isReadOnly else { return }
        page.focus(session.title.isEmpty && session.text.isEmpty ? view.title : view)
    }

    func stopEditing() {
        page.focus(nil)
        view.endEditing(true)
        view.resignFirstResponder()
    }

    func find() { view.findInteraction?.presentFindNavigator(showingReplace: false) }

    func format(_ format: NoteFormat) {
        guard !isReadOnly, view.markedTextRange == nil else { return }
        if format == .link { linker?.edit(); return }
        let text: String = view.text, selection = view.selectedRange
        let (edit, name): (TextEdit?, String) = switch format {
        case .block(let b): (MarkdownEditing.toggle(b, text, selection), "Format")
        case .wrap(let mark): (MarkdownEditing.wrap(mark, text, selection), "Format")
        case .indent(let n): (MarkdownEditing.indent(text, selection, by: n), n > 0 ? "Indent" : "Outdent")
        case .link: (nil, "")
        case .table: (Self.table(text, selection), "Insert Table")
        case .tick: (MarkdownEditing.tick(text, selection), "Check Item")
        case .tickAll(let done): (MarkdownEditing.tickAll(done, text, selection), done ? "Check All" : "Uncheck All")
        case .moveTicked: (MarkdownEditing.moveTickedDown(text, selection), "Move Checked to Bottom")
        case .move(let up): (MarkdownEditing.move(text, selection, up: up), up ? "Move Up" : "Move Down")
        }
        if let edit { apply(edit, name: name) }
    }

    /// Two columns and a row to fill in, on lines of their own, with the first heading selected.
    static func table(_ text: String, _ selection: NSRange) -> TextEdit {
        let s = text as NSString, line = s.lineRange(for: NSRange(location: NSMaxRange(selection), length: 0))
        let words = s.substring(with: line).trimmingCharacters(in: .newlines)
        // Below the line the cursor is on, or in its place if there's nothing on it.
        let at = line.location + words.utf16.count, before = words.isEmpty ? "" : "\n\n"
        let new = before + "| Column 1 | Column 2 |\n|---|---|\n|  |  |\n"
        return TextEdit(NSRange(location: at, length: 0), new, selection: NSRange(location: at + before.utf16.count + 2, length: 8))
    }

    private func tab(_ levels: Int) {
        if levels > 0, linker?.takeHighlighted() == true { return }
        if let edit = MarkdownEditing.indent(view.text, view.selectedRange, by: levels) { apply(edit, name: levels > 0 ? "Indent" : "Outdent") }
        else if !lineIsList || MarkdownEditing.isInCode(view.text, at: view.selectedRange.location) {
            if levels > 0 { view.insertText("\t") } else { page.focus(view.title) }
        }
    }

    private func newline(_ range: NSRange) -> Bool {
        if !isApplying, linker?.takeHighlighted() == true { return true }
        guard !isApplying, let edit = MarkdownEditing.newline(view.text, range) else { return false }
        // On an empty item it's no new line, but one level out, or the end of the list.
        apply(edit, name: edit.text.contains(where: \.isNewline) ? NoteHistory.typing : "Outdent")
        return true
    }

    /// Backspace just after a list's mark takes the whole mark away.
    private func deleteMark(_ caret: Int) -> Bool {
        let l = line(at: caret)
        if deletePicture(caret, l.range) { return true }
        guard !isApplying, l.line.isList, caret == l.range.location + l.line.prefix, !MarkdownEditing.isInCode(view.text, at: caret) else { return false }
        apply(TextEdit(NSRange(location: l.range.location, length: l.line.prefix), "", selection: NSRange(location: l.range.location, length: 0)), name: "Remove List")
        return true
    }

    /// Backspace at the end of an image's line takes the image away, and at the start of the words under it goes to it first,
    /// rather than joining them to its Markdown.
    private func deletePicture(_ caret: Int, _ line: NSRange) -> Bool {
        guard !isApplying else { return false }
        if let picture = pictureLine(at: caret), caret == NSMaxRange(picture.range) {
            apply(TextEdit(picture.range, "", selection: NSRange(location: picture.range.location, length: 0)))
            return true
        }
        guard caret == line.location, caret > 0, let above = pictureLine(at: caret - 1) else { return false }
        let isEmpty = view.textStorage.mutableString.substring(with: line).allSatisfy(\.isNewline)
        if isEmpty { return false }
        view.selectedRange = NSRange(location: NSMaxRange(above.range), length: 0)
        return true
    }

    /// Typing right before or after an image starts a line of its own, so that the image stays one.
    private func typeBeside(_ range: NSRange, _ new: String) -> Bool {
        guard range.length == 0, !new.isEmpty, let picture = pictureLine(at: range.location) else { return false }
        if range.location == NSMaxRange(picture.range) {
            apply(TextEdit(range, "\n" + new, selection: NSRange(location: range.location + 1 + new.utf16.count, length: 0)))
        } else if range.location == picture.range.location {
            apply(TextEdit(range, new + "\n", selection: NSRange(location: range.location + new.utf16.count, length: 0)))
        } else { return false }
        return true
    }

    /// The image a line is, and where, without its line ending.
    private func pictureLine(at location: Int) -> (picture: NoteImage, range: NSRange)? {
        let s = view.textStorage.mutableString
        guard location <= s.length else { return nil }
        var start = 0, contents = 0
        s.getLineStart(&start, end: nil, contentsEnd: &contents, for: NSRange(location: location, length: 0))
        let range = NSRange(location: start, length: contents - start)
        guard range.length > 0, view.textStorage.attribute(.noteImage, at: start, effectiveRange: nil) != nil, let p = NoteImages.image(in: s.substring(with: range)) else { return nil }
        return (p, range)
    }

    // MARK: Images

    /// The line showing an image, nearest to where it was: the text may have changed since.
    private func line(of id: UUID, near location: Int) -> (picture: NoteImage, range: NSRange)? {
        var best: (picture: NoteImage, range: NSRange)?
        let s = view.textStorage
        s.enumerateAttribute(.noteImage, in: NSRange(location: 0, length: s.length)) { value, range, _ in
            guard (value as? NoteImage)?.id == id, let l = pictureLine(at: range.location) else { return }
            if best.map({ abs($0.range.location - location) > abs(l.range.location - location) }) ?? true { best = l }
        }
        return best
    }

    /// Full screen, or why it isn't there.
    private func open(_ v: NotePictureView, onStatus: Bool) {
        guard let picture = v.picture, let files, let presenter else { return }
        if v.trouble != nil { return v.load() }
        if onStatus { return askToRetry(v) }
        guard v.image != nil else { return }
        let location = v.location
        PictureViewer.present(picture, v.image, from: presenter, files: files, source: { [weak self] in self?.view.picture(picture.id, near: location) },
                              describe: isReadOnly ? nil : { [weak self] in self?.describe(picture.id, near: location, $0) },
                              delete: isReadOnly ? nil : { [weak self] in self?.remove(picture.id, near: location) })
    }

    private func askToRetry(_ v: NotePictureView) {
        guard let id = v.id, let why = v.failure else { return }
        let alert = UIAlertController(title: "This image hasn’t been sent", message: why + " It’s safe on this device.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Not Now", style: .cancel))
        let retry = UIAlertAction(title: "Retry", style: .default) { [weak self] _ in self?.files?.retry(id) }
        alert.addAction(retry)
        alert.preferredAction = retry
        presenter?.present(alert, animated: true)
    }

    private func describe(_ id: UUID, near location: Int, _ words: String) {
        guard let l = line(of: id, near: location) else { return }
        var edit = TextEdit(l.range, AttachmentLink.markdown(id, alt: words))
        edit.selection = Self.moved(view.selectedRange, by: edit)
        apply(edit, name: "Describe Image")
    }

    private func remove(_ id: UUID, near location: Int) {
        guard let l = line(of: id, near: location) else { return }
        // Its line goes too, but for the last, which has no end to take.
        let whole = view.textStorage.mutableString.lineRange(for: l.range), was = view.selectedRange
        apply(TextEdit(whole, "", selection: NSRange(location: Self.moved(was.location, by: TextEdit(whole, "")), length: 0)), name: "Delete Image")
    }

    private func menu(for v: NotePictureView) -> UIMenu? {
        guard let picture = v.picture, let files else { return nil }
        let id = picture.id, location = v.location
        func trouble(_ title: String, _ error: any Error) { presenter?.present(NoteFile.alert(title, error), animated: true) }
        var items: [UIMenuElement] = [
            UIAction(title: "Copy", image: UIImage(systemName: "document.on.document")) { _ in
                Task {
                    guard let a = files.attachment(id), let data = try? await files.data(for: id) else { return }
                    UIPasteboard.general.setData(data, forPasteboardType: (UTType(mimeType: a.mime) ?? .image).identifier)
                }
            },
            UIAction(title: "Share…", image: UIImage(systemName: "square.and.arrow.up")) { [weak self, weak v] _ in
                Task {
                    guard let self, let presenter = self.presenter else { return }
                    do { try await NoteFile.share(id, named: picture.alt, files: files, from: presenter) { $0.sourceView = v ?? self.view } } catch { trouble("Couldn’t share the image", error) }
                }
            },
            UIAction(title: "Save to Photos", image: UIImage(systemName: "square.and.arrow.down")) { _ in
                Task { do { try await NoteFile.saveToPhotos(id, files: files) } catch { trouble("Couldn’t save the image", error) } }
            },
        ]
        if !isReadOnly {
            items.append(UIMenu(options: .displayInline, children: [UIAction(title: "Delete", image: UIImage(systemName: "trash"), attributes: .destructive) { [weak self] _ in self?.remove(id, near: location) }]))
        }
        return UIMenu(children: items)
    }

    /// Where a link goes: an image or file opens here, anything else outside the note.
    func follow(_ link: String) {
        guard let id = AttachmentLink.ids(in: link).first else { return openLink(link) }
        guard let files, let presenter else { return }
        var name = ""
        let s = view.textStorage
        s.enumerateAttribute(.noteFile, in: NSRange(location: 0, length: s.length)) { value, range, stop in
            if value as? UUID == id { name = s.mutableString.substring(with: range); stop.pointee = true }
        }
        Task { do { try await NoteFile.open(id, named: name, files: files, from: presenter) } catch { presenter.present(NoteFile.alert("Couldn’t open it", error), animated: true) } }
    }

    private var lineIsList: Bool { line(at: view.selectedRange.location).line.isList }

    private func line(at location: Int) -> (range: NSRange, line: MarkdownLine) {
        let s = view.textStorage.mutableString, r = s.lineRange(for: NSRange(location: min(location, s.length), length: 0))
        return (r, MarkdownLine(s.substring(with: r).trimmingCharacters(in: .newlines)))
    }

    private func pasteLink(_ url: String) -> Bool {
        guard let scheme = URL(string: url)?.scheme?.lowercased(), Self.schemes.contains(scheme),
              Self.url(url) != nil, let edit = MarkdownEditing.link(view.text, pasting: url, over: view.selectedRange) else { return false }
        apply(edit, name: "Add Link")
        return true
    }

    static let paste = "Paste"

    /// Words from the pasteboard, as one step. Formatted ones become Markdown unless the plain ones are what's wanted, as in code
    /// or for Paste and Match Style. Plain ones go in exactly as they came.
    private func paste(isPlain: Bool) -> Bool {
        guard !isReadOnly, view.markedTextRange == nil else { return false }
        let board = UIPasteboard.general, at = view.selectedRange, text: String = view.text
        if !isPlain, !MarkdownEditing.isLiteral(text, at: at.location),
           let rich = RichPaste.read(html: board.data(forPasteboardType: UTType.html.identifier), rtf: board.data(forPasteboardType: UTType.rtf.identifier)) {
            apply(rich.insertion(into: text, at: at), name: Self.paste)
            return true
        }
        guard let words = board.string, !words.isEmpty else { return false }
        // Text from another note may show its images, which this one then needs for itself.
        let own = files?.adopt(words, into: id) ?? words
        if !typeBeside(at, own) { apply(TextEdit(at, own, selection: NSRange(location: at.location + own.utf16.count, length: 0)), name: Self.paste) }
        return true
    }

    /// Makes an edit as if it had been typed: one step of undo.
    func apply(_ e: TextEdit, name: String = NoteHistory.typing) {
        // What was typed until now is a step before this one.
        finishComposing()
        guard !put([e]).isEmpty else { return }
        if let s = e.selection { selectApplied(s) }
        lastCaret = view.selectedRange.location
        typed(name)
        if view.isFirstResponder { page.revealCaret() }
    }

    /// Moves the cursor as part of an edit, not as a step away from it.
    private func selectApplied(_ r: NSRange) {
        isApplying = true
        view.selectedRange = r
        isApplying = false
    }

    /// Ticks or unticks the item on a line, leaving the cursor and the keyboard as they are.
    func toggleCheck(at location: Int) {
        guard !isReadOnly, view.markedTextRange == nil, let e = MarkdownEditing.toggleCheck(view.text, at: location) else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        view.ticked = location
        var edit = e
        edit.selection = view.selectedRange
        apply(edit, name: "Check Item")
    }

    /// Where links in notes may go. Agents write notes too, so nothing else is opened.
    private static let schemes: Set<String> = ["http", "https", "mailto", "tel", "bureau"]

    /// Where a link in a note goes, or nil if it may not. One without a scheme, such as `example.com:8080`, is a web address.
    static func url(_ link: String) -> URL? {
        func allowed(_ s: String) -> URL? { URL(string: s).flatMap { schemes.contains($0.scheme?.lowercased() ?? "") ? $0 : nil } }
        guard let url = allowed(link) ?? (link.contains("://") ? nil : allowed("https://" + link)) else { return nil }
        guard url.scheme?.lowercased() == "bureau" else { return url }
        // Only to show something. No note has a reason to point Bureau at another server, or to fill in a to-do for me.
        return switch AppLink(url) { case .route(.list), .route(.record): url; default: nil }
    }
}

// MARK: Text view

extension NoteEditor: UITextViewDelegate, NSTextStorageDelegate {
    func textStorage(_ storage: NSTextStorage, didProcessEditing mask: NSTextStorage.EditActions, range: NSRange, changeInLength delta: Int) {
        guard mask.contains(.editedCharacters) else { return }
        for spot in spots { spot.value?.follow(range, delta) }
        guard let old = edited else { edited = range; return }
        // What changed before is now somewhere else.
        let start = min(old.location, range.location), end = max(NSMaxRange(old) + (range.location < NSMaxRange(old) ? delta : 0), NSMaxRange(range))
        edited = NSRange(location: start, length: max(0, min(end, storage.length) - start))
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText new: String) -> Bool {
        if textView === view.title {
            guard textView.markedTextRange == nil, new.contains(where: \.isNewline) else { return true }
            if new == "\n" {
                view.selectedRange = NSRange(location: 0, length: 0)
                view.becomeFirstResponder()
            } else if let a = textView.position(from: textView.beginningOfDocument, offset: range.location), let b = textView.position(from: a, offset: range.length),
                      let r = textView.textRange(from: a, to: b) {
                textView.replace(r, withText: new.split(whereSeparator: \.isNewline).joined(separator: " "))
            }
            return false
        }
        guard !isApplying, view.markedTextRange == nil else { return true }
        // Text from another note may show its images, which this one then needs for itself.
        if let files, new.utf16.count > 36, case let own = files.adopt(new, into: id), own != new {
            if !typeBeside(range, own) { apply(TextEdit(range, own, selection: NSRange(location: range.location + own.utf16.count, length: 0))) }
            return false
        }
        if new == "\n" { return !newline(range) }
        if typeBeside(range, new) { return false }
        if new.isEmpty, range.length == 1, view.selectedRange.length == 0, NSMaxRange(range) == view.selectedRange.location { return !deleteMark(NSMaxRange(range)) }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        if textView === view.title {
            titleChanged()
            titleTyped()
        } else if !isApplying { typed() }
    }

    func textViewDidChangeSelection(_ textView: UITextView) {
        guard textView === view, !isApplying, view.markedTextRange == nil else { return }
        // Moved without typing, so what's typed next is a step of its own. While typing this comes before `typed`.
        if edited == nil, settled != view.selectedRange {
            settled = view.selectedRange
            steps.close()
        }
        // A word was being composed when something arrived.
        if edited == nil, view.text != session.text { pull() }
        keepCaretOffMarks()
        lastCaret = view.selectedRange.location
        activate()
        if edited == nil { linker?.moved() }
    }

    /// The cursor doesn't stop among a list mark's characters, which can't be seen: it goes on the way it was going.
    private func keepCaretOffMarks() {
        let r = view.selectedRange
        guard r.length == 0, view.isFirstResponder, edited == nil else { return }
        let l = line(at: r.location), words = l.range.location + l.line.prefix
        guard l.line.isList, r.location < words, !MarkdownEditing.isInCode(view.text, at: r.location) else { return }
        let back = lastCaret == words && r.location == words - 1 && l.range.location > 0
        view.selectedRange = NSRange(location: back ? MarkdownEditing.endOfLine(before: l.range.location, in: view.text) : words, length: 0)
    }

    func textViewDidBeginEditing(_ textView: UITextView) {
        isEditing = true
        isInText = textView === view
        if textView === view { activate() }
        page.barShows = textView === view
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if textView === view {
            linker?.closeCompletion()
            composed()
            activate()
        }
        // The cursor may be on its way from the title to the text.
        Task {
            isEditing = view.isFirstResponder || view.title.isFirstResponder
            isInText = view.isFirstResponder
            page.barShows = isInText
        }
        if textView === view.title || !view.title.isFirstResponder { session.save() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === view, view.title.frame.maxY > 0 else { return }
        linker?.moved()
        let now = view.contentOffset.y + view.contentInset.top > view.title.frame.maxY - 8
        if now != isScrolled { withAnimation(.smooth(duration: 0.2)) { isScrolled = now } }
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard textView === view else { return nil }
        let link = linker?.menu(for: range), suggestedActions = (link.map { [$0] } ?? []) + suggestedActions
        guard range.length > 0, !isReadOnly else { return link.map { _ in UIMenu(children: suggestedActions) } }
        func action(_ title: String, _ symbol: String, _ format: NoteFormat) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.format(format) }
        }
        return UIMenu(children: suggestedActions + [UIMenu(title: "Format", image: UIImage(systemName: "bold.italic.underline"), children: [
            action("Bold", "bold", .wrap("**")), action("Italic", "italic", .wrap("*")), action("Link…", "link", .link),
        ])])
    }
}

// MARK: Taps on checkboxes and links

extension NoteEditor: UIGestureRecognizerDelegate {
    /// A link opens unless I'm editing, when a tap puts the cursor in it.
    private func link(at point: CGPoint) -> String? { view.isFirstResponder && !isReadOnly ? nil : view.link(at: point) }

    // Asked as the finger lands, so that every other touch goes to the text at once.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        let p = touch.location(in: view)
        return (!isReadOnly && view.check(at: p) != nil) || view.picture(at: p) == nil && link(at: p) != nil
    }

    // Nothing of the text view's own may take the tap too: that would bring the keyboard up.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer) && (other.view === view || other.view?.isDescendant(of: view) ?? false)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let p = g.location(in: view)
        if !isReadOnly, let location = view.check(at: p) { toggleCheck(at: location) } else if let link = link(at: p) { follow(link) }
    }
}

// MARK: The page

/// The text view, and the format bar over the keyboard. The bar follows this window's keyboard, also as it's dragged away.
final class NotePage: UIView {
    private weak var editor: NoteEditor?
    private let view: NoteTextView, bar: NoteFormatBar
    private var wanted: UIView?
    /// What covers the page's top and bottom: the glass buttons, and the screen's own edge.
    var covered = UIEdgeInsets.zero { didSet { if covered != oldValue { setNeedsLayout() } } }
    var barShows = false {
        didSet {
            guard barShows != oldValue else { return }
            setNeedsLayout()
            let reduce = UIAccessibility.isReduceMotionEnabled
            if barShows, !reduce { bar.transform = CGAffineTransform(translationX: 0, y: 14).scaledBy(x: 0.96, y: 0.96) }
            UIView.animate(springDuration: 0.35, bounce: 0.15, options: [.allowUserInteraction, .beginFromCurrentState]) {
                bar.alpha = barShows ? 1 : 0
                bar.transform = barShows || reduce ? .identity : CGAffineTransform(translationX: 0, y: 14)
            }
        }
    }

    init(editor: NoteEditor) {
        self.editor = editor
        (view, bar) = (editor.view, editor.bar)
        super.init(frame: .zero)
        addSubview(view)
        addSubview(bar)
        bar.alpha = 0
        bar.translatesAutoresizingMaskIntoConstraints = false
        let area = safeAreaLayoutGuide
        let fill = bar.widthAnchor.constraint(equalTo: area.widthAnchor, constant: -24)
        fill.priority = .defaultHigh
        NSLayoutConstraint.activate([
            bar.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor, constant: -8),
            bar.centerXAnchor.constraint(equalTo: area.centerXAnchor), fill, bar.widthAnchor.constraint(lessThanOrEqualToConstant: 440),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        view.frame = bounds
        let keyboard = bounds.maxY - keyboardLayoutGuide.layoutFrame.minY
        let bottom = max(covered.bottom, keyboard) + (barShows ? NoteFormatBar.height + 20 : 24)
        let insets = UIEdgeInsets(top: covered.top, left: 0, bottom: bottom, right: 0), old = view.contentInset
        guard insets != old else { return }
        let atTop = view.contentOffset.y <= -old.top + 0.5
        view.contentInset = insets
        view.verticalScrollIndicatorInsets = insets
        if atTop { view.contentOffset.y = -insets.top }
        editor?.scrollViewDidScroll(view)
        if bottom > old.bottom { revealCaret() }
    }

    /// Keeps the line being typed above the format bar. In a long note where that is starts as a guess, which changes as the text
    /// around it is laid out, also over the next frames. So it's followed until it holds still, or until I scroll or move on.
    func revealCaret() {
        following?.cancel()
        guard scrollToCaret() else { return }
        let selection = view.selectedRange
        following = Task { [weak self] in
            var still = 0
            for _ in 0..<40 where still < 5 {
                try? await Task.sleep(for: .milliseconds(16))
                guard !Task.isCancelled, let self, !view.isTracking, !view.isDecelerating, view.selectedRange == selection else { return }
                still = scrollToCaret() ? 0 : still + 1
            }
        }
    }

    private var following: Task<Void, Never>?

    // MARK: Notes to link to

    private var choices: (any UIView & UIContentView)?
    var showsChoices: Bool { choices != nil }

    /// The list `>>` opens: under that line, or over it when there's more room there, and scrolling when there isn't enough.
    func show(_ completion: NoteCompletion?, at location: Int, choose: @escaping (NoteLinkChoice) -> Void) {
        let top = covered.top + 4, bottom = bounds.maxY - view.contentInset.bottom + (barShows ? 12 : 0)
        // Gone while its line is scrolled out of sight.
        guard let completion, !completion.choices.isEmpty, let start = view.position(from: view.beginningOfDocument, offset: location),
              case let line = convert(view.caretRect(for: start), from: view), line.minY.isFinite, line.maxY > top, line.minY < bottom else {
            choices?.removeFromSuperview()
            choices = nil
            return
        }
        let full = NoteCompletionRows.height(completion.choices.count)
        let below = bottom - line.maxY - 6, above = line.minY - 6 - top, isBelow = below >= min(full, max(above, 0), NoteCompletionRows.row * 3.5), height = min(full, max(isBelow ? below : above, NoteCompletionRows.row * 1.5))
        let width = min(NoteCompletionRows.width, bounds.width - 24)
        let new = UIHostingConfiguration {
            ScrollViewReader { scroller in
                ScrollView { NoteCompletionRows(completion: completion, choose: choose) }
                    .scrollBounceBehavior(.basedOnSize)
                    .onChange(of: completion.highlighted) { if let c = completion.choice { scroller.scrollTo(c.id) } }
            }
            // Tinted enough that the note doesn't show through.
            .background(Palette.card.opacity(0.7), in: .rect(cornerRadius: 18))
            .glassEffect(.regular, in: .rect(cornerRadius: 18))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 5)
        }.margins(.all, 0)
        let list: any UIView & UIContentView
        if let old = choices { old.configuration = new; list = old } else {
            list = new.makeContentView()
            list.backgroundColor = .clear
            addSubview(list)
            choices = list
        }
        list.frame = CGRect(x: min(max(line.minX - 14, 12), bounds.width - width - 12), y: isBelow ? line.maxY + 6 : line.minY - 6 - height, width: width, height: height)
    }

    /// Whether it had to move.
    private func scrollToCaret() -> Bool {
        guard view.isFirstResponder, let end = view.selectedTextRange?.end else { return false }
        let caret = view.caretRect(for: end), was = view.contentOffset.y
        guard caret.minY.isFinite, !caret.isNull else { return false }
        let top = was + view.contentInset.top, bottom = was + view.bounds.height - view.contentInset.bottom
        if caret.minY - 12 < top { view.contentOffset.y = max(caret.minY - 12, 0) - view.contentInset.top }
        else if caret.maxY + 12 > bottom { view.contentOffset.y = caret.maxY + 12 - view.bounds.height + view.contentInset.bottom }
        guard abs(view.contentOffset.y - was) > 0.5 else { return false }
        view.layoutIfNeeded()
        return true
    }

    // MARK: Focus

    /// Gives a field the keyboard, once the page is on screen.
    func focus(_ field: UIView?) {
        wanted = field
        if window != nil { take() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil, wanted != nil { Task { take() } }
    }

    private func take() {
        guard let field = wanted else { return }
        wanted = nil
        field.becomeFirstResponder()
    }
}
