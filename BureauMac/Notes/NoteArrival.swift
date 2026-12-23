import AppKit
import BureauKit

/// Where a note opens: at the words a search found, or where I left it on this Mac. The page is put there as soon as it's laid
/// out, and again as the height of what's above the text comes in, until I scroll or a moment has passed.
struct NoteArrival {
    enum Place { case top, left(ReadingPlace), match(NSRange) }
    var place: Place
    var began: Date?
    /// The match has been pointed out.
    var isShown = false
}

extension NoteEditor {
    /// To where I left it, which is only the start for a note never opened here.
    func arrive() {
        guard let place = library.notesHere.place(in: id) else { return }
        page.setSelectedRange(NSRange(location: NoteTables.outside(place.cursor.location(in: text), in: page.string), length: 0))
        arrival = NoteArrival(place: .left(place))
    }

    /// To the first match of a search, pointed out as Find does, with Find Next going on from there. A note found by its title
    /// or a tag opens at the top.
    func find(_ words: SearchWords) {
        guard let match = words.place(in: text) else {
            page.setSelectedRange(NSRange(location: 0, length: 0))
            // One kept from before may have been scrolled down, and only has its insets back once it's in a window.
            arrival = NoteArrival(place: .top)
            return settle()
        }
        showText()
        finding {
            page.setSelectedRange(match)
            page.find(.setSearchString)
            // In a table the words stay selected, which is what shows their cell.
            if tableRange(at: match.location) == nil { page.setSelectedRange(NSRange(location: NSMaxRange(match), length: 0)) }
        }
        arrival = NoteArrival(place: .match(match))
        settle()
    }

    func settle() {
        guard var now = arrival, page.window != nil, (page.textContainer?.size.width ?? 0) > 0, page.visibleRect.height > 0 else { return }
        if let began = now.began, Date().timeIntervalSince(began) > 1 { arrival = nil; return }
        if now.began == nil { now.began = Date() }
        switch now.place {
        case .top: page.scroll(NSPoint(x: 0, y: -scroll.contentInsets.top))
        case _ where page.hidesText: break
        case .left(let place):
            if let top = place.top { scroll(to: top.location(in: text), offset: place.offset) }
        case .match(let range):
            guard NSMaxRange(range) <= page.string.utf16.count else { arrival = nil; return }
            // A third of the way down, where the eye is.
            let cell = NoteTables.cell(at: range.location, in: tableText)
            if let cell { cell.grid.reveal(cell.place) }
            scroll(to: range.location, offset: (page.visibleRect.height / 3).rounded())
            if !now.isShown {
                now.isShown = true
                page.paper?.light()
                Task { [weak self] in
                    // Once the page is still, or it would point at where the words were.
                    try? await Task.sleep(for: .milliseconds(350))
                    guard let self, page.window != nil, case .match(let same)? = arrival?.place, same == range else { return }
                    guard NoteTables.cell(at: range.location, in: tableText) != nil else { return page.showFindIndicator(for: range) }
                    try? await Task.sleep(for: .seconds(2))
                    clearFound()
                }
            }
        }
        arrival = now
    }

    /// Remembers where I am, for the next time it's opened on this Mac.
    func keepReadingPlace() {
        // Not there yet, so this isn't where I left it.
        guard page.window != nil, !page.hidesText, note != nil, arrival == nil || arrival?.began != nil else { return }
        let top = firstLineShown()
        library.leave(id, at: ReadingPlace(top: top.map { TextSpot(at: $0.character, in: text) }, offset: Double(top?.offset ?? 0), cursor: TextSpot(at: tables.isOpen ? tables.location : page.selectedRange().location, in: text)))
    }
}
