import BureauCore
import Foundation
import Observation

/// One open note: what's in the editor, kept in step with the replica in both directions.
///
/// Typing is written to the replica within a moment, and sent to the server at the first pause, so a paragraph is one
/// revision rather than hundreds. A change that arrives meanwhile, from another device or an agent, is merged into the
/// text by line; the editor applies the new `text` as small edits (`TextEdit.edits(from:to:)`), so the selection and undo survive.
@MainActor
@Observable
public final class NoteSession: Identifiable {
    public let id: UUID
    public private(set) var title: String
    /// What the editor shows. Changes by itself when another device's change arrives.
    public private(set) var text: String
    /// What I'd typed, whole, when the same lines were changed elsewhere and that version is the one showing.
    /// `keepMine()` puts it back; `keepTheirs()` lets it go.
    public private(set) var conflict: String?

    /// The version that was showing when `conflict` was set, so what's typed after that survives `keepMine()`.
    @ObservationIgnored private var conflictShown = ""
    /// The text both versions came from, so `keepMine()` can tell the lines that clash from others' changes elsewhere in the note.
    @ObservationIgnored private var conflictBase = ""
    /// What I last wrote and the server's text beneath it, until the server's answer has come back: only then is it known
    /// whether the same lines were changed elsewhere.
    @ObservationIgnored private var undelivered: (base: String, mine: String)?
    /// `serverCopies` as of then.
    @ObservationIgnored private var copies: Int64 = 0
    /// Every text written since the server last had them all. The one that clashed is kept there as a conflict copy.
    @ObservationIgnored private var written: Set<String> = []

    @ObservationIgnored private let library: Library
    /// The replica's text and title as this session last saw them: what typing since then is based on.
    @ObservationIgnored private var seen: String
    @ObservationIgnored private var seenTitle: String
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var unsentSince: Date?
    @ObservationIgnored private var isSaving = false

    static let saveDelay: Duration = .milliseconds(500)
    static let pause: Duration = .seconds(3)
    static let longestUnsent: TimeInterval = 30

    init(_ note: Note, in library: Library) {
        id = note.id
        self.library = library
        (title, seenTitle, text, seen) = (note.title, note.title, note.body, note.body)
        hadWords = !note.isBlank
    }

    public var ref: RecordRef { RecordRef(.note, id) }
    public var hasUnsavedChanges: Bool { !text.isExactly(seen) || title != seenTitle }

    /// - Parameter base: the text the editor started from, when it may be behind `text`: a change can arrive while an
    ///   input method is composing, when the editor can't take it in. `new` is then merged into what's here.
    public func edit(text new: String, from base: String? = nil) {
        guard !new.isExactly(text) else { return }
        if let base, !base.isExactly(text) {
            let merged = TextMerge.merge(base: base, current: text, incoming: new)
            if !merged.isClean {
                // While the question is open, the rest of the word goes with my version there.
                if let mine = conflict { conflict = TextMerge.merge(base: base, current: mine, incoming: new).text; written.insert(mine) }
                else { setConflict(new, over: merged.text, from: base) }
            }
            guard !merged.text.isExactly(text) else { return }
            text = merged.text
        } else {
            text = new
        }
        saveSoon()
    }

    public func edit(title new: String) {
        guard new != title else { return }
        title = new
        saveSoon()
    }

    /// What an editor does to hand over the last of what's been typed, such as a word still being composed.
    @ObservationIgnored private var unhanded: [ObjectIdentifier: () -> Void] = [:]
    public func beforeSaving(_ editor: AnyObject, _ give: @escaping () -> Void) { unhanded[ObjectIdentifier(editor)] = give }

    private func saveSoon() {
        guard saving == nil else { return }
        saving = Task { [weak self] in
            try? await Task.sleep(for: Self.saveDelay)
            guard !Task.isCancelled else { return }
            self?.write()
        }
    }

    /// Writes what's been typed now and sends it. Call when the note is closed.
    public func save() {
        for give in unhanded.values { give() }
        write()
        if unsentSince != nil { send() }
    }

    private func write() {
        saving?.cancel()
        saving = nil
        guard !isSaving, hasUnsavedChanges else { return }
        if !title.allSatisfy(\.isWhitespace) || !text.allSatisfy(\.isWhitespace) { hadWords = true }
        isSaving = true
        let done = writeChanges()
        isSaving = false
        guard done else { return }
        sendSoon()
        // Each change written is read back with whatever else has arrived.
        refresh()
    }

    private func writeChanges() -> Bool {
        if title != seenTitle {
            let new = title
            guard library.run(sends: false, { try library.store.perform(.set(["title": .string(new)]), on: ref) }) else { return false }
            seenTitle = new
        }
        guard !text.isExactly(seen) else { return true }
        let mine = text, base = seen
        var clash: String?
        let done = library.run(sends: false) {
            if try !library.isStored(body: base, of: ref) {
                let shown = try library.store.record(ref)?.fields[Schema.body]?.string ?? ""
                if !shown.isExactly(base) { clash = Self.clash(shown, contested, (base, mine)) }
            }
            try library.store.editNote(ref, body: mine, seen: base)
        }
        guard done else { return false }
        written.insert(mine)
        // Read back by `run`: merged, if someone else changed it.
        seen = library.snapshot.note(id)?.body ?? (try? library.store.record(ref))??.fields[Schema.body]?.string ?? mine
        text = seen
        if let clash { setConflict(mine, over: seen, from: clash) } else { undelivered = (serverText ?? undelivered?.base ?? base, seen); copies = serverCopies }
        return true
    }

    /// What `shown` and mine both came from, if the same lines of it are different in the two: what I'd written and the
    /// server hadn't answered, or what I've typed since I last saw the note. Each is compared with what it was based on: against
    /// an older text, my own lines would look like someone else's.
    private static func clash(_ shown: String, _ mine: (base: String, mine: String)?...) -> String? {
        mine.lazy.compactMap(\.self).first { TextMerge.merge(base: $0.base, current: shown, incoming: $0.mine).conflicts > 0 }?.base
    }

    /// What `undelivered` says, unless the server has taken it all and set nothing of mine aside: then whoever changed those
    /// lines since had mine before them.
    private var contested: (base: String, mine: String)? {
        (try? library.store.isAwaitingDelivery(ref)) == false && serverCopies <= copies ? nil : undelivered
    }

    /// How many conflict copies of the note the server says there are.
    private var serverCopies: Int64 { (try? library.store.serverRecord(ref))??.fields[Schema.conflicts]?.int ?? 0 }
    private var serverText: String? { (try? library.store.serverRecord(ref))??.fields[Schema.body]?.string }

    /// Tells sync at the next pause in typing, or after a while without one.
    private func sendSoon() {
        let since = unsentSince ?? Date()
        unsentSince = since
        guard Date().timeIntervalSince(since) < Self.longestUnsent else { return send() }
        sending?.cancel()
        sending = Task { [weak self] in
            try? await Task.sleep(for: Self.pause)
            guard !Task.isCancelled else { return }
            self?.send()
        }
    }

    private func send() {
        sending?.cancel()
        (sending, unsentSince) = (nil, nil)
        library.onLocalChange()
    }

    /// The library changed: takes in what's new, merging it with anything not written yet.
    func refresh() {
        guard !isSaving, let note = library.snapshot.note(id) else { return }
        if title == seenTitle, title != note.title { title = note.title }
        seenTitle = note.title
        defer { if undelivered != nil, (try? library.store.isAwaitingDelivery(ref)) == false { (undelivered, written) = (nil, []) } }
        guard !note.body.isExactly(seen) else { return }
        guard text.isExactly(seen) else { return write() }
        // Written here already, but another change to the same lines got to the server first.
        if let mine = contested {
            if let base = Self.clash(note.body, mine) { setConflict(mine.mine, over: note.body, from: base) }
            else { undelivered = (serverText ?? mine.base, note.body) }
        }
        (text, seen) = (note.body, note.body)
    }

    private func setConflict(_ mine: String, over shown: String, from base: String) {
        // The first is the one with everything that was typed; a second while it's open would only have what's left.
        if conflict == nil { (conflict, conflictShown, conflictBase) = (mine, shown, base) }
        undelivered = nil
    }

    /// Puts back what I'd typed on the lines that clashed. Everything else in the version that's showing stays.
    public func keepMine() {
        guard let mine = conflict else { return }
        settle()
        // The current side wins a clash, so mine is that here.
        let kept = TextMerge.merge(base: conflictBase, current: mine, incoming: conflictShown).text
        // What's been typed, or has arrived, since the question came up stays, unless it's on the very same lines.
        edit(text: TextMerge.merge(base: conflictShown, current: kept, incoming: text).text)
        save()
    }

    public func keepTheirs() { settle() }

    /// The choice is made, for the copy the server kept of my version too.
    private func settle() {
        if let conflict { library.settleCopies(of: written.union([conflict]), in: ref) }
        (conflict, written) = (nil, [])
    }

    /// How many windows show the note, counted by those that call `opened()`.
    @ObservationIgnored private var viewers = 0
    /// Whether there were ever words in it: clearing a note isn't the same as never starting it.
    @ObservationIgnored private var hadWords = false

    /// Call when a window shows the note, if several can, so leaving it in one doesn't take a blank note from another.
    public func opened() { viewers += 1 }

    /// Call when a note is left. One never written in is taken away rather than kept, as Apple Notes does, unless
    /// it's on the server already: someone may be writing in it on another device. One that was emptied stays, since that can be a slip.
    public func close() {
        viewers = max(0, viewers - 1)
        save()
        guard viewers == 0, !hadWords else { return }
        if let note = library.snapshot.note(id), note.isBlank, note.kind == .note, note.agentName == nil, library.snapshot.linkedTodos(of: ref).isEmpty {
            library.discardBlank(ref, unlessSent: true)
        }
    }
}
