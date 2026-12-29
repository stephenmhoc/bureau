import BureauCore
import BureauKit
import Observation
import SwiftUI

/// Something a note can link to, in a list of them.
struct NoteLinkChoice: Hashable, Identifiable {
    enum Target: Hashable { case record(UUID), new(String) }
    var target: Target
    var title: String
    var symbol: String
    /// The project or area it's in.
    var place: String?
    var id: Target { target }

    /// How it's read out.
    var spoken: String { place.map { "\(title), \($0)" } ?? title }

    static func note(_ n: Note, _ s: LibrarySnapshot) -> Self {
        Self(target: .record(n.id), title: n.displayTitle, symbol: "note.text", place: s.homeTitle(of: n).flatMap { $0.isEmpty ? nil : $0 })
    }

    static func name(project: UUID?, area: UUID?, _ s: LibrarySnapshot) -> String? { s.homeTitle(project: project, area: area).flatMap { $0.isEmpty ? nil : $0 } }
}

/// The list that `>>` opens at the cursor: notes to link to, and last a new one by the name typed. It follows what's typed
/// after the `>>`, and goes when that's no longer a name.
@Observable
final class NoteCompletion {
    private(set) var choices: [NoteLinkChoice] = []
    private(set) var highlighted: Int?
    @ObservationIgnored private(set) var query: LinkTyping.Query
    #if os(macOS)
    private static let most = 7
    #else
    // Over a phone's keyboard there's room for a few.
    private static let most = 4
    #endif

    init(_ query: LinkTyping.Query, for note: UUID, in library: Library) {
        self.query = query
        find(note, library)
    }

    func update(_ new: LinkTyping.Query, for note: UUID, in library: Library) {
        let isSame = new.words == query.words
        query = new
        // What another device does to the list doesn't move the row about to be chosen.
        if !isSame { find(note, library) }
    }

    /// Nothing is found before anything's typed when this is the only note.
    private func find(_ note: UUID, _ library: Library) {
        let new = query
        let s = library.snapshot, name = new.words.trimmingCharacters(in: .whitespaces)
        let notes = s.notes(titled: name, except: note, limit: Self.most)
        choices = notes.map { .note($0, s) }
        if !name.isEmpty { choices.append(NoteLinkChoice(target: .new(name), title: "New note called “\(name)”", symbol: "square.and.pencil")) }
        // At the start of a line it may be a quote being typed, so there Return makes a new note only when that's been picked.
        highlighted = choices.isEmpty || (new.startsLine && notes.isEmpty) ? nil : 0
    }

    var choice: NoteLinkChoice? { highlighted.flatMap { choices.indices.contains($0) ? choices[$0] : nil } }

    /// ↑ and ↓, going round at the ends.
    func move(by n: Int) {
        guard !choices.isEmpty else { return }
        highlighted = ((highlighted ?? (n > 0 ? -1 : 0)) + n + choices.count) % choices.count
    }

    /// The edit that makes a choice the link, and the new note it needs, in the same list as this one. That's a step of its own
    /// in Undo, before the link's.
    func take(_ choice: NoteLinkChoice, for note: UUID, in library: Library, undo: UndoManager?) -> TextEdit? {
        switch choice.target {
        case .record(let id): return library.snapshot.title(of: id).map { LinkTyping.link(query, to: $0, id) }
        case .new(let name):
            let n = library.snapshot.note(note)
            guard let id = library.addNote(name, in: n?.place ?? NotePlace(), undo: undo) else { return nil }
            return LinkTyping.link(query, to: name, id)
        }
    }
}

/// The list's rows, which each app puts at the cursor its own way.
struct NoteCompletionRows: View {
    let completion: NoteCompletion
    let choose: (NoteLinkChoice) -> Void
    #if os(macOS)
    static let row: CGFloat = 24, inset: CGFloat = 5, width: CGFloat = 320
    private let size: CGFloat = 13, corner: CGFloat = 6
    #else
    static let row: CGFloat = 44, inset: CGFloat = 6, width: CGFloat = 320
    private let size: CGFloat = 16, corner: CGFloat = 12
    #endif

    static func height(_ count: Int) -> CGFloat { CGFloat(count) * row + inset * 2 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(completion.choices.enumerated()), id: \.element.id) { i, c in
                let isOn = i == completion.highlighted
                Button { choose(c) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: c.symbol).font(.system(size: size - 1)).foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(Palette.metaIcon)).frame(width: size + 5)
                        Text(c.title).foregroundStyle(isOn ? .white : Palette.ink).layoutPriority(1)
                        Spacer(minLength: 8)
                        if let place = c.place { Text(place).font(.system(size: size - 2)).foregroundStyle(isOn ? AnyShapeStyle(.white.opacity(0.85)) : AnyShapeStyle(Palette.muted)) }
                    }
                    .font(.system(size: size))
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: Self.row)
                    .background(isOn ? Color.accentColor : .clear, in: .rect(cornerRadius: corner))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(c.spoken)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(Self.inset)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Notes to link to")
        .accessibilityIdentifier("linkChoices")
    }
}

/// What ⌘K edits: a new link in place of what's selected, or the one the cursor is in. One field takes an address or finds
/// something to link to; the other is the words.
@Observable
final class LinkDraft: Identifiable {
    let library: Library
    let note: UUID
    /// The link being changed, or nil for a new one.
    let link: MarkdownEditing.Link?
    /// What it goes in place of, as it was.
    @ObservationIgnored let range: NSRange
    @ObservationIgnored let original: String
    @ObservationIgnored private let startingAddress: String
    @ObservationIgnored private let startingName: String

    /// An address, words to look for, or the title of what was chosen.
    var address: String { didSet { if address != oldValue { find() } } }
    var name: String
    var highlighted: Int?
    private var chosen: (id: UUID, title: String)?

    /// nil where there can't be a link: in code, over several lines, on an image.
    /// - Parameter copied: an address to start with, when it isn't a link already.
    init?(_ text: String, at selection: NSRange, note: UUID, in library: Library, copied: String? = nil) {
        let s = text as NSString, selection = MarkdownEditing.linkable(text, selection)
        let link = MarkdownEditing.link(in: text, at: selection), range = link?.range ?? selection
        guard link != nil || MarkdownEditing.canLink(text, selection) else { return nil }
        (self.library, self.note, self.link, self.range) = (library, note, link, range)
        original = s.substring(with: range)
        let words = RichText(markdown: link?.words ?? original).blocks.flatMap(\.runs).map(\.text).joined().trimmingCharacters(in: .whitespaces)
        let isAddress = link == nil && LinkAddress.read(original).map { !$0.hasPrefix("mailto:") } == true
        let named = link?.isBare == true || isAddress ? "" : words
        (name, startingName) = (named, named)
        var goes = link?.url ?? (isAddress ? original : copied.flatMap(LinkAddress.read)) ?? ""
        if let id = RecordLink.id(goes), let title = library.snapshot.title(of: id) { (chosen, goes) = ((id, title), title) }
        (address, startingAddress) = (goes, goes)
        find()
    }

    /// An address on its own is a link for as long as it's there.
    var canRemove: Bool { link?.isBare == false }

    var target: UUID? { chosen.flatMap { $0.title == address ? $0.id : nil } }

    /// Where it would go, or nil while there's nowhere.
    var url: String? {
        if let target { return RecordLink.url(target) }
        // One already in the note that couldn't be typed here can keep its address.
        return link != nil && address == startingAddress ? link?.url : LinkAddress.read(address)
    }

    /// Said when it links from one area to another: the title goes along, to whoever or whatever may see only this note's area.
    var warning: String? {
        let s = library.snapshot
        guard let target, let here = s.area(s.note(note).flatMap(s.areaID(of:))) else { return nil }
        let there = s.area(target) ?? s.area(s.note(target).flatMap(s.areaID(of:)) ?? s.todo(target).flatMap(s.areaID(of:)) ?? s.project(target)?.area)
        guard let there, there.id != here.id else { return nil }
        return "It’s in \(there.title.isEmpty ? "another area" : there.title). Its title will be in this note, in \(here.title.isEmpty ? "its area" : here.title)."
    }

    /// What could be meant, the last edited notes first, then to-dos and projects. Return takes the first, unless what's typed is
    /// an address: `notes.md` is one, and may be a note's title too.
    private(set) var choices: [NoteLinkChoice] = []

    private func find() {
        choices = found()
        highlighted = choices.isEmpty || address.isEmpty || url != nil ? nil : 0
    }

    private func found() -> [NoteLinkChoice] {
        if target != nil || link != nil && address == startingAddress || url != nil && (address.contains(":") || address.contains("@")) { return [] }
        let s = library.snapshot, q = address.trimmingCharacters(in: .whitespaces)
        let notes = s.notes(titled: q, except: note, limit: q.isEmpty ? 5 : 6).map { NoteLinkChoice.note($0, s) }
        guard !q.isEmpty else { return notes }
        let projects = s.projects.filter { $0.isOpen && $0.title.localizedStandardContains(q) }.prefix(3)
            .map { NoteLinkChoice(target: .record($0.id), title: $0.title, symbol: "circle", place: s.area($0.area)?.title) }
        let todos = library.search(q, limit: 20).filter { ($0.isOpen || $0.isDone) && !$0.title.isEmpty }.prefix(4)
            .map { NoteLinkChoice(target: .record($0.id), title: $0.title, symbol: $0.isDone ? "checkmark.square" : "square", place: NoteLinkChoice.name(project: s.projectID(of: $0), area: $0.area, s)) }
        return notes + projects + todos
    }

    func choose(_ c: NoteLinkChoice) {
        guard case .record(let id) = c.target else { return }
        if name.isEmpty { name = c.title }
        chosen = (id, c.title)
        address = c.title
        find()
    }

    /// The link as it goes in the note.
    var markdown: String? {
        guard let url else { return nil }
        let words = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return MarkdownEditing.link(named: words.isEmpty ? target.flatMap(library.snapshot.title(of:)) ?? "" : words,
                                    as: name == startingName && !name.isEmpty ? link?.words ?? original : nil, to: url)
    }

    /// Whether what it's about is still at a place.
    func isThere(in text: String, at place: NSRange) -> Bool {
        let s = text as NSString
        return NSMaxRange(place) <= s.length && s.substring(with: place) == original
    }

    /// The change to the note: over what was selected, or if that has been written over from elsewhere since, beside it.
    /// - Parameter place: where what was selected is now.
    func edit(_ new: String, in text: String, at place: NSRange) -> TextEdit {
        let s = text as NSString, at = min(place.location, s.length), length = min(place.length, s.length - at)
        let range = NSRange(location: at, length: length), isThere = isThere(in: text, at: range)
        return TextEdit(isThere ? range : NSRange(location: NSMaxRange(range), length: 0), new, selection: NSRange(location: (isThere ? at : NSMaxRange(range)) + new.utf16.count, length: 0))
    }
}

extension Library {
    /// Why a link has nowhere to go, or nil when it has.
    func problem(_ route: AppRoute) -> String? {
        let s = snapshot
        let (id, isThere): (UUID, Bool)
        switch route {
        case .record(let r): (id, isThere) = (r, s.title(of: r) != nil)
        case .list(.project(let p)): (id, isThere) = (p, s.project(p) != nil)
        case .list(.area(let a)): (id, isThere) = (a, s.area(a) != nil)
        case .list(.folder(let f)): (id, isThere) = (f, s.folder(f) != nil)
        case .list(let l) where l.partTitle != nil: (id, isThere) = (l.area!, s.area(l.area) != nil)
        default: return nil
        }
        // Something else can have that id only when the link was written wrong.
        return isThere ? nil : s.title(of: id) == nil ? missing(id) : "This link doesn’t go to anything in Bureau."
    }
}

/// The notes that link to this one, under its title: quiet, and nothing at all when there are none.
struct LinkedFrom: View {
    let note: UUID
    let color: Color
    let size: CGFloat
    let open: (UUID) -> Void
    @Environment(Library.self) private var library
    private static let few = 3

    var body: some View {
        let notes = library.snapshot.notes(linkingTo: note)
        if !notes.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "arrow.turn.down.right").font(.system(size: size - 2)).accessibilityHidden(true)
                Text("Linked from").fixedSize()
                ForEach(notes.prefix(Self.few)) { n in
                    Button { open(n.id) } label: { Text(n.displayTitle).underline(true, color: color.opacity(0.35)).contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                }
                if notes.count > Self.few {
                    Menu("\(notes.count - Self.few) more") { ForEach(notes.dropFirst(Self.few).prefix(40)) { n in Button(n.displayTitle) { open(n.id) } } }
                        .menuStyle(.button).buttonStyle(.plain).fixedSize()
                }
            }
            .font(.system(size: size))
            .foregroundStyle(color)
            .lineLimit(1)
            .accessibilityElement(children: .contain)
        }
    }
}
