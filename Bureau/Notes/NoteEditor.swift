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
    /// Whether that's a table's cell.
    private(set) var isInCell = false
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
    @ObservationIgnored private(set) lazy var tables = NoteTableEditor(self)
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
    /// One made in a table's cell, which follows it by itself.
    @ObservationIgnored private var isCellEdit = false
    /// And it's only words, so that its line is still the row it was.
    @ObservationIgnored private var isInRow = false
    /// Where the selection was before it last moved.
    @ObservationIgnored private var lastSelection = NSRange()
    @ObservationIgnored private var isClosed = false
    /// For where this device left each note.
    @ObservationIgnored let library: Library
    /// Where to go once the page is laid out: see `NoteArrival`.
    @ObservationIgnored var arrival: NoteArrival?
    @ObservationIgnored var settling: Task<Void, Never>?

    /// The images and files in notes. nil only when their folder can't be opened.
    @ObservationIgnored var files: AttachmentStore? { didSet { if files !== oldValue { filesChanged() } } }
    /// How many images are still being read.
    var adding = 0
    @ObservationIgnored var picker: NotePicker?
    /// Its revisions, once History has been opened, and whether it's open now.
    private(set) var history: NoteHistoryModel?
    var showsHistory = false
    /// What a handwritten note shows, and whether it's one.
    private(set) var shows = PageMode.saved
    @ObservationIgnored private(set) var paper: NotePaper?
    @ObservationIgnored private var attachments: [UUID: Attachment] = [:]
    /// Shown in the note, but not here yet: their records come with a sync of their own.
    @ObservationIgnored private var missing: Set<UUID> = []
    @ObservationIgnored private var spots: [Weak<NoteSpot>] = []
    private struct Weak<T: AnyObject> { weak var value: T? }

    var id: UUID { session.id }

    init(_ session: NoteSession, isJournal: Bool, in library: Library) {
        self.session = session
        self.library = library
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
            focusText()
        }
        view.onReturn = { [weak self] in self?.newline($0) ?? false }
        view.onDeleteMark = { [weak self] in self?.deleteMark($0) ?? false }
        // After the event that did it: the text view may be halfway through putting the word in.
        view.onComposed = { [weak self] in Task { self?.composed() } }
        view.title.onComposed = { [weak self] in Task { self?.titleTyped() } }
        view.onTick = { [weak self] in self?.toggleCheck(at: $0) }
        view.onOpen = { [weak self] in self?.follow($0) }
        view.cell.editor = self
        view.openTable = { [weak self] in self?.tables }
        view.onOpenCell = { [weak self] in self?.tables.open($0, at: $1, $2) }
        view.onWidth = { [weak self] in self?.setTables(); self?.setPictures() }
        view.shape = { [weak self] in self?.shape($0) ?? .zero }
        view.pictureSource = { [weak self] in self?.files }
        view.pictureMenu = { [weak self] in self?.menu(for: $0) }
        view.onOpenPicture = { [weak self] in self?.open($0, onStatus: $1) }
        view.onPasteFiles = { [weak self] in self?.pasteFiles() ?? false }
        view.textDropDelegate = self
        view.textDragDelegate = self
        view.title.textDragDelegate = self
        view.pasteConfiguration = isJournal ? nil : UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.text, .url, .image, .item].map(\.identifier))
        view.onDeleteAtStart = { [weak self] in self?.view.title.becomeFirstResponder() }
        bar.perform = { [weak self] in self?.format($0) }
        bar.hide = { [weak self] in self?.stopEditing() }
        bar.tables = { [weak self] in self?.tables }
        bar.breakLine = { [weak self] in self?.view.cell.breakLine() }
        bar.add = { [weak self] in self?.pick($0) }
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped))
        tap.delegate = self
        view.addGestureRecognizer(tap)
        page.registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { [weak self] (_: NotePage, _) in self?.restyle() }
        // Before it's on screen: where it opens depends on what shows.
        if let note = library.snapshot.note(session.id) { setPaper(note.pageImage, isUnread: note.isUnread) }
        observe()
    }

    // MARK: A handwritten page

    /// The page behind the note, which can be another image once it has been written on again.
    func setPaper(_ new: NoteImage?, isUnread: Bool) {
        let record = new.flatMap { files?.attachment($0.id) }, paper = new.map { NotePaper($0, width: record?.width, height: record?.height) }
        // Its name can change while the record is on its way.
        if paper != self.paper {
            self.paper = paper
            view.paper = paper
            applyShows()
        }
        let words = paper == nil ? "Write something" : isUnread ? "Not transcribed yet. You can write what it says here." : "Nothing is written here."
        if !isReadOnly, view.placeholder.text != words {
            view.placeholder.text = words
            view.setNeedsLayout()
        }
    }

    func show(_ new: PageMode) {
        guard new != shows else { return }
        if new == .page { stopEditing() }
        PageMode.save(new)
        change(to: new)
        if view.hidesText { page.becomeFirstResponder() }
    }

    private func change(to new: PageMode) {
        let anchor = shows == .page ? nil : anchor()
        stopSettling()
        shows = new
        if page.isFirstResponder { page.resignFirstResponder() }
        UIView.transition(with: view, duration: UIAccessibility.isReduceMotionEnabled ? 0.12 : 0.24, options: [.transitionCrossDissolve, .allowUserInteraction]) { [self] in
            applyShows()
            view.layoutIfNeeded()
            if let anchor, new != .page { restore(anchor, at: anchor.location) } else { view.contentOffset.y = -view.contentInset.top }
        }
    }

    private func applyShows() {
        view.shows = shows
        // Out of sight, the text mustn't take the cursor.
        let shown = !view.hidesText
        if !isReadOnly, view.isEditable != shown { (view.isEditable, view.isSelectable) = (shown, shown) }
    }

    /// The text is about to be written in or gone to, so it has to show. That isn't choosing what to see from now on.
    func showText() { if view.hidesText { change(to: .both) } }

    /// From the title.
    private func focusText() {
        showText()
        page.focus(view)
    }

    /// The page full screen, or another try at loading it.
    func openPage() { if let sheet = view.sheet, view.window?.rootViewController?.presentedViewController == nil { open(sheet, onStatus: false) } }

    /// Whether the page is there to be opened.
    var isHandwritten: Bool { library.snapshot.note(id)?.page != nil }

    private func open(_ sheet: NotePaperView) {
        guard let picture = sheet.picture, let files, let presenter else { return }
        PictureViewer.present(picture, sheet.image, from: presenter, files: files, source: { [weak sheet] in sheet?.isHidden == false ? sheet : nil },
                              shown: { [weak sheet] in sheet?.shown ?? 1 }, isPaper: true, describe: nil, delete: nil)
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
        guard view.markedTextRange == nil, !tables.isComposing else { return }
        // Typed since, in this same moment, such as a word that was just composed: that goes in first, merged.
        guard view.text.utf16.elementsEqual(synced.utf16) else { return typed() }
        let new = session.text
        // Not `!=`, to which two ways to write an accent are the same.
        guard !view.text.utf16.elementsEqual(new.utf16) else { return }
        let edits = TextEdit.edits(from: view.text, to: new), selection = view.selectedRange, anchor = anchor()
        func moved(_ p: Int) -> Int { edits.reduce(p) { Self.moved($0, by: $1) } }
        for change in put(edits) { steps.rebase(over: change) }
        view.placeholder.isHidden = !new.isEmpty
        // Before a cell is opened or settled, which takes any difference for my typing.
        synced = new
        view.undo.changed()
        // Whatever the text's selection is by now, the cell's is what counts.
        defer {
            tables.follow()
            // What arrived can have made a table of the line the cursor is on.
            if !tables.isOpen, view.isFirstResponder, !isReadOnly, view.selectedRange.length == 0, tableRange(at: view.selectedRange.location) != nil { goOn(at: view.selectedRange) }
        }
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

    struct Anchor { var location: Int; var y: CGFloat }

    /// The first line in sight, to keep it where it is. nil at the top, where there's nothing above to move it.
    func anchor() -> Anchor? {
        guard view.window != nil, view.contentOffset.y > -view.contentInset.top + 1 else { return nil }
        let top = CGPoint(x: view.textContainerInset.left + 1, y: view.contentOffset.y + view.contentInset.top)
        guard top.y > view.textContainerInset.top, let p = view.closestPosition(to: top) else { return nil }
        return Anchor(location: view.offset(from: view.beginningOfDocument, to: p), y: view.caretRect(for: p).minY - view.contentOffset.y)
    }

    func restore(_ anchor: Anchor, at location: Int) {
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
            let change = NoteHistory.Change(location: e.range.location, removed: old, inserted: e.text)
            if !isCellEdit { tables.moved(over: change) }
            return change
        }
    }

    /// The text in a string of Swift's own. Comparing UIKit's takes several times as long, which is felt when typing in a long note.
    private var words: String { String(decoding: Array(view.text.utf16), as: UTF16.self) }

    /// The text changed, by typing or by an edit here. Half a word being composed isn't handed over: it would be saved and sent.
    /// - Parameter known: what changed, if that needn't be looked for.
    private func typed(_ name: String = NoteHistory.typing, _ known: NoteHistory.Change? = nil) {
        view.placeholder.isHidden = !view.text.isEmpty
        guard view.markedTextRange == nil else { return }
        var new = words
        let base = synced
        // Composing that was given up changes nothing, and what arrived meanwhile can go in.
        guard let change = known ?? NoteHistory.Change(from: base, to: new) else {
            styleEdited()
            return pull()
        }
        // A list's numbers follow its items, as part of the same step.
        let numbers = known != nil ? [] : MarkdownEditing.renumbering(from: base, to: new, change: change.removedRange, length: change.inserted.utf16.count,
                                                  isCommand: ![NoteHistory.typing, Self.paste].contains(name), isPaste: name == Self.paste)
        var changes = [change]
        if !numbers.isEmpty {
            let selection = numbers.reduce(view.selectedRange) { Self.moved($0, by: $1) }
            changes += put(numbers)
            selectApplied(selection)
            lastCaret = selection.location
            new = words
        }
        styleEdited()
        if name != NoteHistory.typing || Date().timeIntervalSince(lastTyped) > 4 { steps.close() }
        lastTyped = Date()
        steps.record(changes, name: name, before: settled, after: view.selectedRange)
        if name != NoteHistory.typing { steps.close() }
        (synced, settled) = (new, view.selectedRange)
        view.undo.changed()
        if known == nil { tables.follow() }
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
        tables.settle()
        // Also a word that was just accepted, which `composed` hasn't got to.
        if !isApplying, !view.text.utf16.elementsEqual(synced.utf16) { typed() }
    }

    // MARK: Undo

    func undo() {
        finishComposing()
        guard !isReadOnly, steps.canUndo else { return }
        showText()
        if let step = steps.takeUndo() { replay(step.changes.reversed().map(\.reversed), selecting: step.before) }
    }

    func redo() {
        finishComposing()
        guard !isReadOnly, steps.canRedo else { return }
        showText()
        if let step = steps.takeRedo() { replay(step.changes, selecting: step.after) }
    }

    private func replay(_ changes: [NoteHistory.Change], selecting selection: NSRange) {
        _ = put(changes.map { TextEdit($0.removedRange, $0.inserted) })
        let length = view.textStorage.length
        selectApplied(NSMaxRange(selection) <= length ? selection : NSRange(location: length, length: 0))
        view.placeholder.isHidden = length > 0
        styleEdited()
        let base = synced, after = view.selectedRange
        synced = words
        (settled, lastCaret) = (view.selectedRange, view.selectedRange.location)
        session.edit(text: synced, from: base)
        tables.follow()
        goOn(at: after)
        if session.text != synced { pull() }
        if view.isWriting { page.revealCaret() }
    }

    /// After a command: in the cell the selection is in, or out of the one that was open.
    private func goOn(at selection: NSRange) {
        guard tables.isOpen || view.isFirstResponder else { return }
        if let t = tableRange(at: selection.location), selection.length < t.length - 1 { tables.open(at: selection) } else if tables.isOpen {
            tables.close()
            selectApplied(selection)
            view.becomeFirstResponder()
        }
    }

    /// Puts another text in place of this one, as one step to undo.
    private func replace(with text: String, name: String) {
        let edits = TextEdit.edits(from: view.text, to: text), before = view.selectedRange
        guard !edits.isEmpty else { return }
        steps.record(put(edits), name: name, before: before, after: view.selectedRange)
        steps.close()
        styleEdited()
        tables.follow()
        view.placeholder.isHidden = !text.isEmpty
        (synced, settled) = (words, view.selectedRange)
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
        showText()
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
        keepReadingPlace()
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
        view.placeholder.numberOfLines = 0
        view.placeholder.text = isReadOnly ? "" : view.placeholder.text ?? "Write something"
        view.placeholder.isHidden = !view.text.isEmpty
        titleChanged()
        guard view.markedTextRange == nil else { return }
        edited = nil
        active = activeLines
        style(nil)
        view.typingAttributes = styler.base
        view.setNeedsLayout()
        tables.look()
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
        view.setNeedsLayout()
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

    /// Makes tables grids that fit the page. Without a range, all of them, as when the page's width changes.
    private func setTables(around range: NSRange? = nil, isGrid: Bool = false) {
        let storage = view.textStorage, room = view.room, writing = view.isFirstResponder && view.selectedRange.length == 0 ? view.selectedRange.location : nil
        // Even an edit that changes nothing has the text laid out again.
        guard room > 0, view.markedTextRange == nil, storage.mutableString.range(of: "|", options: .literal).location != NSNotFound else { return }
        NoteTables.style(storage, around: range ?? NSRange(location: 0, length: storage.length), styler: styler, room: room, isGrid: isGrid, writing: writing)
        if range == nil { tables.look() }
    }

    private var activeLines: NSRange? {
        guard view.isFirstResponder else { return nil }
        let s = view.textStorage.mutableString, r = view.selectedRange
        return NSMaxRange(r) <= s.length ? s.lineRange(for: r) : nil
    }

    private func styleEdited() {
        let new = activeLines, storage = view.textStorage
        // The rest of the line it ended in, which may be a line of its own now.
        let edited = edited.map { NSRange(location: $0.location, length: min($0.length + 1, storage.length - $0.location)) }
        if let edited, isInRow { setTables(around: edited, isGrid: true) } else if let edited {
            style(edited)
            // The line that was active too, unless that did it. Not what's between them, which can be most of a long note.
            let done = storage.mutableString.lineRange(for: NSIntersectionRange(edited, NSRange(location: 0, length: storage.length)))
            if let old = active, !NSLocationInRange(old.location, done) { style(NSRange(location: old.location, length: 0)) }
        }
        (self.edited, isInRow) = (nil, false)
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
        showText()
        page.focus(session.title.isEmpty && session.text.isEmpty ? view.title : view)
    }

    func stopEditing() {
        page.focus(nil)
        // The title is inside the text, which UIKit would give the cursor to next: the keyboard would come back only to go again.
        view.isLeaving = true
        defer { view.isLeaving = false }
        view.endEditing(true)
        view.resignFirstResponder()
    }

    func find() {
        showText()
        view.findInteraction?.presentFindNavigator(showingReplace: false)
    }

    func format(_ format: NoteFormat) {
        guard !isReadOnly, view.markedTextRange == nil else { return }
        showText()
        if format == .link { linker?.edit(); return }
        if format == .table { return insertTable() }
        if tables.isOpen { return view.cell.format(format) }
        let text: String = view.text, selection = view.selectedRange
        let (edit, name): (TextEdit?, String) = switch format {
        case .block(let b): (MarkdownEditing.toggle(b, text, selection), "Format")
        case .wrap(let mark): (MarkdownEditing.wrap(mark, text, selection), "Format")
        case .indent(let n): (MarkdownEditing.indent(text, selection, by: n), n > 0 ? "Indent" : "Outdent")
        case .link, .table: (nil, "")
        case .tick: (MarkdownEditing.tick(text, selection), "Check Item")
        case .tickAll(let done): (MarkdownEditing.tickAll(done, text, selection), done ? "Check All" : "Uncheck All")
        case .moveTicked: (MarkdownEditing.moveTickedDown(text, selection), "Move Checked to Bottom")
        case .move(let up): (MarkdownEditing.move(text, selection, up: up), up ? "Move Up" : "Move Down")
        }
        if let edit { apply(edit, name: name) }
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
        if !isApplying, range.length == 0, finishDashes(range.location) { return true }
        guard !isApplying, let edit = MarkdownEditing.newline(view.text, range) else { return false }
        // On an empty item it's no new line, but one level out, or the end of the list.
        apply(edit, name: edit.text.contains(where: \.isNewline) ? NoteHistory.typing : "Outdent")
        return true
    }

    /// Backspace just after a list's mark goes out a level, and on the first takes the whole mark away.
    private func deleteMark(_ caret: Int) -> Bool {
        let l = line(at: caret)
        // On the line under a table, it's selected first. An empty line just goes.
        if !isApplying, caret == l.range.location, caret > 0, !view.textStorage.mutableString.substring(with: l.range).allSatisfy(\.isNewline), let (range, grid) = NoteTables.table(at: caret - 1, in: view.textStorage) {
            view.selectedRange = NSRange(location: range.location, length: grid.table.contents.length)
            return true
        }
        if deletePicture(caret, l.range) { return true }
        guard !isApplying, l.line.isList, caret == l.range.location + l.line.prefix, !MarkdownEditing.isInCode(view.text, at: caret) else { return false }
        if l.line.indent > 0, let edit = MarkdownEditing.indent(view.text, NSRange(location: caret, length: 0), by: -1) { apply(edit, name: "Outdent"); return true }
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
        if let sheet = v as? NotePaperView { return open(sheet) }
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
        finishComposing()
        guard let l = line(of: id, near: location) else { return }
        var edit = TextEdit(l.range, AttachmentLink.markdown(id, alt: words))
        edit.selection = Self.moved(view.selectedRange, by: edit)
        apply(edit, name: "Describe Image")
    }

    private func remove(_ id: UUID, near location: Int) {
        finishComposing()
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
        if !isReadOnly, !(v is NotePaperView) {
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

    static func isLink(_ s: String) -> Bool { URL(string: s)?.scheme.map { schemes.contains($0.lowercased()) } ?? false && url(s) != nil }

    /// One address on the pasteboard, or what Copy Link gives, whose own the pasteboard doesn't count as one.
    static func address(on board: UIPasteboard) -> String? {
        if board.hasURLs, let url = board.url?.absoluteString, isLink(url) { return url }
        guard board.hasWords, let words = board.words?.trimmingCharacters(in: .whitespacesAndNewlines), RecordLink.id(words) != nil else { return nil }
        return words
    }

    private func pasteLink(_ url: String) -> Bool {
        guard Self.isLink(url), let edit = MarkdownEditing.link(view.text, pasting: url, over: view.selectedRange) else { return false }
        apply(edit, name: "Add Link")
        return true
    }

    static let paste = "Paste"

    /// Words from the pasteboard, as one step. Formatted ones become Markdown unless the plain ones are what's wanted, as in code
    /// or for Paste and Match Style. Plain ones go in exactly as they came.
    private func paste(isPlain: Bool) -> Bool {
        guard !isReadOnly, view.markedTextRange == nil else { return false }
        let board = UIPasteboard.general, at = view.selectedRange, text: String = view.text
        let copied = board.copied, formatted = copied?.rich, isFormatted = !isPlain && !MarkdownEditing.isLiteral(text, at: at.location)
        if isFormatted, copied == nil || formatted != nil,
           let rich = formatted ?? RichPaste.read(html: board.data(forPasteboardType: UTType.html.identifier), rtf: board.data(forPasteboardType: UTType.rtf.identifier)) {
            apply(besideTables(rich.insertion(into: text, at: at)), name: Self.paste)
            return true
        }
        guard let words = isFormatted ? copied?.markdown ?? board.string : board.words, !words.isEmpty else { return false }
        // Text from another note may show its images, which this one then needs for itself.
        let own = files?.adopt(words, into: id) ?? words
        if !typeBeside(at, own) { apply(besideTables(TextEdit(at, own, selection: NSRange(location: at.location + own.utf16.count, length: 0))), name: Self.paste) }
        return true
    }

    /// The same, but kept from running into a table above or below it.
    private func besideTables(_ edit: TextEdit) -> TextEdit { MarkdownTable.protecting(view.textStorage.mutableString, edit.range, edit.text, table: { tableRange(at: $0) }) ?? edit }

    /// Makes an edit as if it had been typed: one step of undo.
    func apply(_ e: TextEdit, name: String = NoteHistory.typing) {
        // What was typed until now is a step before this one.
        finishComposing()
        guard !put([e]).isEmpty else { return }
        if let s = e.selection { selectApplied(s) }
        lastCaret = view.selectedRange.location
        typed(name)
        if let s = e.selection { goOn(at: s) }
        if view.isWriting { page.revealCaret() }
    }

    /// Moves the cursor as part of an edit, not as a step away from it.
    private func selectApplied(_ r: NSRange) {
        isApplying = true
        view.selectedRange = r
        isApplying = false
    }

    /// Ticks or unticks the item on a line, leaving the cursor and the keyboard as they are.
    func toggleCheck(at location: Int) {
        guard !isReadOnly else { return }
        // A word being composed goes in first, which can move the line.
        let spot = spot(location)
        finishComposing()
        let location = spot.location
        guard let e = MarkdownEditing.toggleCheck(view.text, at: location) else { return }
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

// MARK: Tables

extension NoteEditor: NoteTableHost {
    var tableText: NSTextStorage { view.textStorage }
    var cellField: any NoteCellField { view.cell }
    var canEditTables: Bool { !isReadOnly }

    /// The whole of the table a place in the text is in.
    func tableRange(at location: Int) -> NSRange? { NoteTables.table(at: location, in: view.textStorage)?.range }

    /// An empty table under the line the cursor is on, or under the table it's in, ready to be written in.
    private func insertTable() {
        finishComposing()
        guard let (edit, start) = MarkdownTable.inserting(in: view.text, at: view.selectedRange) else { return }
        if !view.isWriting { view.becomeFirstResponder() }
        tables.close()
        apply(edit, name: "Insert Table")
        tables.open(MarkdownTable.Place(0, 0), at: start, .start)
    }

    /// Return after dashes typed by hand makes the table, with a row to go on in.
    private func finishDashes(_ at: Int) -> Bool {
        let s = view.textStorage.mutableString
        guard tableRange(at: at) == nil, let t = MarkdownTable(s, at: at), at == NSMaxRange(t.line(nil)), t.rowCount == 1, var edit = t.insertingRow(at: 1), let new = t.applying(edit, to: s) else { return false }
        edit.selection = NSRange(location: new.range(1, 0).location, length: 0)
        apply(edit, name: "Insert Table")
        return true
    }

    func applyFromTable(_ edit: TextEdit, name: String, selecting location: Int) {
        guard !isReadOnly else { return }
        // Only this change: what's merged with it moves the cell like anything from elsewhere.
        isCellEdit = true
        let change = put([edit]).first
        isCellEdit = false
        guard let change else { return }
        isInRow = tables.isOpen && !(change.removed + change.inserted).contains(where: \.isNewline)
        selectApplied(NSRange(location: min(location, view.textStorage.length), length: 0))
        lastCaret = view.selectedRange.location
        typed(name, change)
    }

    /// What's done next is a step of its own.
    func endTyping() { steps.close() }

    func tableCursorMoved(to location: Int, byTyping: Bool) {
        if !byTyping { steps.close() }
        selectApplied(NSRange(location: min(location, view.textStorage.length), length: 0))
        (settled, lastCaret, lastSelection) = (view.selectedRange, view.selectedRange.location, view.selectedRange)
        linker?.moved()
    }

    func restyleTable(at location: Int) {
        setTables(around: NSRange(location: min(location, view.textStorage.length), length: 0), isGrid: tableRange(at: location) != nil)
        view.setNeedsLayout()
    }

    func placeCell(revealing: Bool) {
        view.layoutTables()
        view.placeCell(revealing: revealing)
        if revealing, view.cell.isFirstResponder { page.revealCaret() }
    }

    func focusCell() {
        if !view.cell.isFirstResponder { view.cell.becomeFirstResponder() }
        page.revealCaret()
    }

    func removeCell() { view.removeCell() }

    func leaveTable(selecting range: NSRange) {
        let length = view.textStorage.length, range = NSMaxRange(range) <= length ? range : NSRange(location: length, length: 0)
        selectApplied(range)
        (settled, lastCaret, lastSelection) = (range, range.location, range)
        view.becomeFirstResponder()
        page.revealCaret()
    }

    func location(besideTable range: NSRange, above: Bool, x: CGFloat) -> Int {
        var start = 0, contents = 0
        view.textStorage.mutableString.getLineStart(&start, end: nil, contentsEnd: &contents, for: NSRange(location: above ? range.location - 1 : NSMaxRange(range), length: 0))
        guard contents > start, let edge = view.position(from: view.beginningOfDocument, offset: above ? contents : start) else { return start }
        guard let p = view.closestPosition(to: CGPoint(x: x + view.textContainerInset.left, y: view.caretRect(for: edge).midY)) else { return start }
        return min(max(start, view.offset(from: view.beginningOfDocument, to: p)), contents)
    }

    var textSelection: NSRange { view.selectedRange }
    func leaveTableAtTop() { view.title.becomeFirstResponder() }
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
                // There's no other way to write above a table that a note starts with.
                if tableRange(at: 0) != nil { apply(TextEdit(NSRange(location: 0, length: 0), "\n", selection: NSRange(location: 0, length: 0))) }
                view.selectedRange = NSRange(location: 0, length: 0)
                showText()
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
            if !typeBeside(range, own) { apply(besideTables(TextEdit(range, own, selection: NSRange(location: range.location + own.utf16.count, length: 0)))) }
            return false
        }
        if new == "\n" { return !newline(range) }
        // Anything that would run words into a table goes beside it instead.
        if let edit = MarkdownTable.protecting(view.textStorage.mutableString, range, new, table: { tableRange(at: $0) }) {
            apply(edit)
            return false
        }
        if typeBeside(range, new) { return false }
        if new.isEmpty, range.length == 1, view.selectedRange.length == 0, NSMaxRange(range) == view.selectedRange.location { return !deleteMark(NSMaxRange(range)) }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        if textView === view.title {
            titleChanged()
            titleTyped()
        } else if !isApplying {
            typed()
            // Deleting can join the cursor's line to a table.
            if view.markedTextRange == nil { keepOutOfTables() }
        }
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
        // Before looking for a table: leaving dashes typed by hand makes one.
        activate()
        keepOutOfTables()
        if edited == nil { linker?.moved() }
        (lastCaret, lastSelection) = (view.selectedRange.location, view.selectedRange)
    }

    /// The cursor never stops in a table's Markdown: it goes into the cell it's come to. A selection has all of a table or none.
    private func keepOutOfTables() {
        let r = view.selectedRange, storage = view.textStorage
        guard edited == nil else { return }
        if r.length > 0 || lastSelection.length > 0 { view.setNeedsLayout() }
        if r.length > 0 {
            let whole = NoteTables.whole(r, from: lastSelection, in: storage)
            if whole != r { isApplying = true; view.selectedRange = whole; isApplying = false }
        } else if !isReadOnly, view.isFirstResponder, tableRange(at: r.location) != nil {
            // From a selected table the cursor goes to either side of it.
            if lastSelection.length > 0, let t = tableRange(at: r.location), lastSelection.location <= t.location, NSMaxRange(lastSelection) >= NSMaxRange(t) - 1 {
                let to = r.location == t.location ? t.location > 0 ? MarkdownEditing.endOfLine(before: t.location, in: view.text) : nil : NSMaxRange(t) > r.location ? NSMaxRange(t) : nil
                if let to { return selectApplied(NSRange(location: to, length: 0)) }
            }
            // From the next line but one it goes straight there.
            var x: CGFloat?
            if abs(r.location - lastCaret) != 1, let old = view.position(from: view.beginningOfDocument, offset: min(lastCaret, storage.length)) { x = view.caretRect(for: old).midX - view.textContainerInset.left }
            _ = tables.enter(r.location, from: lastCaret, x: x)
        }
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
        if textView === view {
            activate()
            // Coming back to the text after being in a cell goes back to the cell, unless a tap is about to choose a place.
            Task { if view.isFirstResponder, !isReadOnly, tableRange(at: view.selectedRange.location) != nil { goOn(at: view.selectedRange) } }
        }
        page.barShows = textView === view
    }

    /// The keyboard went to a cell or away from one.
    func focusMoved() {
        Task {
            isInCell = view.cell.isFirstResponder
            isInText = view.isWriting
            isEditing = isInText || view.title.isFirstResponder
            page.barShows = isInText
            bar.show(isInCell: isInCell)
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        if textView === view {
            linker?.closeCompletion()
            composed()
            activate()
        }
        // The cursor may be on its way from the title to the text.
        focusMoved()
        if textView === view.title || !view.title.isFirstResponder { session.save() }
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === view, view.title.frame.maxY > 0 else { return }
        linker?.moved()
        let now = view.contentOffset.y + view.contentInset.top > view.title.frame.maxY - 8
        if now != isScrolled { withAnimation(.smooth(duration: 0.16)) { isScrolled = now } }
    }

    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard textView === view else { return textView.holdsSetupLink(range) ? UIMenu(children: textView.safe(suggestedActions, for: range)) : nil }
        let link = linker?.menu(for: range), suggestedActions = (link.map { [$0] } ?? []) + view.safe(suggestedActions, for: range)
        guard range.length > 0, !isReadOnly else { return link.map { _ in UIMenu(children: suggestedActions) } }
        func action(_ title: String, _ symbol: String, _ format: NoteFormat) -> UIAction {
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.format(format) }
        }
        return UIMenu(children: suggestedActions + [UIMenu(title: "Format", image: UIImage(systemName: "bold.italic.underline"), children: [
            action("Bold", "bold", .wrap("**")), action("Italic", "italic", .wrap("*")), action("Link…", "link", .link),
        ])])
    }
}

extension NoteEditor: UITextDragDelegate {
    func textDraggableView(_ textDraggableView: UIView & UITextDraggable, itemsForDrag dragRequest: UITextDragRequest) -> [UIDragItem] { (textDraggableView as? UITextView)?.safe(dragRequest) ?? [] }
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

    /// While only its page shows, a note has nowhere to type, but ⌘Z, a shake and three fingers still find what was written.
    override var canBecomeFirstResponder: Bool { view.hidesText }
    override var undoManager: UndoManager? { view.hidesText ? view.undo : super.undoManager }
    /// ⌘Z's own, which a text view has and a plain view doesn't.
    @objc func undo(_ sender: Any?) { undoManager?.undo() }
    @objc func redo(_ sender: Any?) { undoManager?.redo() }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        switch action {
        case #selector(undo(_:)): view.hidesText && undoManager?.canUndo == true
        case #selector(redo(_:)): view.hidesText && undoManager?.canRedo == true
        default: super.canPerformAction(action, withSender: sender)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        view.frame = bounds
        editor?.settle()
        let keyboard = bounds.maxY - keyboardLayoutGuide.layoutFrame.minY
        let bottom = max(covered.bottom, keyboard) + (barShows ? NoteFormatBar.height + 20 : 24)
        let insets = UIEdgeInsets(top: covered.top, left: 0, bottom: bottom, right: 0), old = view.contentInset
        guard insets != old else { return }
        let atTop = view.contentOffset.y <= -old.top + 0.5
        view.contentInset = insets
        view.verticalScrollIndicatorInsets = insets
        if atTop { view.contentOffset.y = -insets.top }
        editor?.scrollViewDidScroll(view)
        if bottom > old.bottom { revealCaret(isArriving: true) }
    }

    /// Keeps the line being typed above the format bar. In a long note where that is starts as a guess, which changes as the text
    /// around it is laid out, also over the next frames. So it's followed until it holds still, or until I scroll or move on.
    /// - Parameter isArriving: the keyboard is coming up, when a guess can look right, hold still and then change. So it's
    ///   followed for the whole time.
    func revealCaret(isArriving: Bool = false) {
        following?.cancel()
        guard scrollToCaret() || isArriving else { return }
        let selection = view.selectedRange
        following = Task { [weak self] in
            var still = 0
            for _ in 0..<40 where isArriving || still < 5 {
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
              case let line = inCell(location) ?? convert(view.caretRect(for: start), from: view), line.minY.isFinite, line.maxY > top, line.minY < bottom else {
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

    /// In a table it's the cell being written in that shows a place in the text.
    private func inCell(_ location: Int) -> CGRect? {
        guard let at = editor?.tables.offset(of: location), let p = view.cell.position(from: view.cell.beginningOfDocument, offset: at) else { return nil }
        return convert(view.cell.caretRect(for: p), from: view.cell)
    }

    /// Whether it had to move.
    private func scrollToCaret() -> Bool {
        let field = view.cell.isFirstResponder ? view.cell : view
        guard field.isFirstResponder, let end = field.selectedTextRange?.end else { return false }
        let caret = view.convert(field.caretRect(for: end), from: field), was = view.contentOffset.y
        guard caret.minY.isFinite, !caret.isNull else { return false }
        let top = was + view.contentInset.top, bottom = was + view.bounds.height - view.contentInset.bottom
        if caret.minY - 12 < top { view.contentOffset.y = max(caret.minY - 12, 0) - view.contentInset.top }
        else if caret.maxY + 12 > bottom { view.contentOffset.y = caret.maxY + 12 - view.bounds.height + view.contentInset.bottom }
        guard abs(view.contentOffset.y - was) > 0.5 else { return false }
        view.layoutIfNeeded()
        return true
    }

    // MARK: VoiceOver

    /// A text view hides what's in it from VoiceOver, so the cells of its tables come after it here.
    override var accessibilityElements: [Any]? {
        get {
            let cells = view.hidesText ? [] : view.tableElements, last: [UIView] = [choices].compactMap(\.self) + (barShows ? [bar] : [])
            if let paper = view.paperElements { return paper + cells + view.tableHandles.filter { $0.superview != nil && !$0.isHidden } + view.afterText + last }
            return cells.isEmpty ? super.accessibilityElements : view.beforeText + [view] + cells + view.tableHandles.filter { $0.superview != nil && !$0.isHidden } + last
        }
        set { super.accessibilityElements = newValue }
    }

    // MARK: Focus

    /// Gives a field the keyboard, once the page is on screen.
    func focus(_ field: UIView?) {
        wanted = field
        if window != nil { take() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { editor?.settle() }
        if window != nil, wanted != nil { Task { take() } }
    }

    private func take() {
        guard let field = wanted else { return }
        wanted = nil
        field.becomeFirstResponder()
    }
}
