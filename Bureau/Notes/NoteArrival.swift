import BureauKit
import UIKit

/// Where a note opens: at the words a search found, or where I left it on this device. How far down that is starts as a guess in
/// a long note, and what's above the text gets its height a moment later, so the page is put there until it holds still.
enum NoteArrival { case left(ReadingPlace), match(NSRange) }

extension NoteEditor {
    /// To where I left it. The cursor is there too, for when I start writing, but the keyboard stays away.
    func arrive() {
        guard let place = library.notesHere.place(in: id) else { return }
        put(cursor: place.cursor.location(in: view.text))
        if place.top != nil, !view.hidesText { go(.left(place)) }
    }

    /// To the first match of a search, lit up for a moment, with Find ready to go on from it. A note found by its title or a tag
    /// opens at the top.
    func find(_ words: SearchWords) {
        guard let match = words.place(in: view.text) else {
            stopSettling()
            put(cursor: 0)
            return view.setContentOffset(CGPoint(x: 0, y: -view.contentInset.top), animated: false)
        }
        showText()
        put(cursor: NSMaxRange(match))
        view.findInteraction?.searchText = (view.text as NSString).substring(with: match)
        go(.match(match))
        view.lightsSheet = true
    }

    private func put(cursor: Int) {
        view.selectedRange = NSRange(location: NoteTables.outside(cursor, in: view.text), length: 0)
    }

    private func go(_ to: NoteArrival) {
        stopSettling()
        arrival = to
        settle()
    }

    func stopSettling() {
        settling?.cancel()
        (settling, arrival) = (nil, nil)
    }

    /// Starts once the page is on screen, and gives way as soon as I touch it.
    func settle() {
        guard let to = arrival, settling == nil, view.window != nil, view.bounds.width > 0 else { return }
        settling = Task { [weak self] in
            var still = 0, glow: UIView?, lit: NoteGrid?
            let selection = self?.view.selectedRange
            for i in 0..<60 where i < 20 || still < 6 {
                guard let self, !Task.isCancelled else { break }
                if view.isTracking || view.isDecelerating || view.selectedRange != selection { break }
                let was = view.contentOffset.y
                switch to {
                case .left(let place): if let top = place.top { scroll(to: top.location(in: view.text), below: place.offset) }
                case .match(let range):
                    guard NSMaxRange(range) <= view.textStorage.length else { break }
                    // A third of the way down what's in sight.
                    scroll(to: range.location, below: (view.bounds.height - view.contentInset.top - view.contentInset.bottom) / 3)
                    if let cell = NoteTables.cell(at: range.location, in: view.textStorage) {
                        // The words themselves aren't drawn: their cell is lit.
                        if lit == nil { cell.grid.reveal(cell.place) }
                        lit = cell.grid
                        cell.grid.found = cell.place
                        view.setNeedsLayout()
                    } else {
                        glow = glow ?? light()
                        glow?.frame = frame(of: range)
                    }
                }
                still = abs(view.contentOffset.y - was) < 0.5 ? still + 1 : 0
                try? await Task.sleep(for: .milliseconds(16))
            }
            guard let self, !Task.isCancelled else {
                glow?.removeFromSuperview()
                lit?.found = nil
                self?.view.setNeedsLayout()
                return
            }
            (settling, arrival) = (nil, nil)
            if let lit {
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    // Unless another search is there now.
                    guard self.settling == nil else { return }
                    lit.found = nil
                    view.setNeedsLayout()
                }
            }
            if let glow { UIView.animate(withDuration: 0.6, delay: 0.9, options: .curveEaseOut) { glow.alpha = 0 } completion: { _ in glow.removeFromSuperview() } }
        }
    }

    private func scroll(to location: Int, below: Double) { restore(Anchor(location: location, y: view.contentInset.top + below), at: location) }

    private func light() -> UIView {
        let light = UIView()
        light.backgroundColor = UIColor(Palette.star).withAlphaComponent(0.35)
        light.layer.cornerRadius = 5
        light.isUserInteractionEnabled = false
        light.accessibilityIdentifier = "match"
        view.addSubview(light)
        return light
    }

    /// Around the words, or their whole line where they aren't drawn, as in an image's name.
    private func frame(of range: NSRange) -> CGRect {
        guard let r = view.textRange(range) else { return .null }
        let words = view.selectionRects(for: r).map(\.rect).filter { $0.width > 1 && $0.height > 1 && !$0.isInfinite }
        if let first = words.first, first.width > 6 { return first.insetBy(dx: -3, dy: -1) }
        let line = view.caretRect(for: r.start), inset = view.textContainerInset
        return CGRect(x: inset.left - 4, y: line.minY - 2, width: view.bounds.width - inset.left - inset.right + 8, height: max(line.height, view.bodySize * 1.4) + 4)
    }

    /// Remembers where I am, for the next time it's opened on this device.
    func keepReadingPlace() {
        // Not there yet, so this isn't where I left it.
        guard view.window != nil, view.bounds.width > 0, arrival == nil, !view.hidesText, library.snapshot.note(id) != nil else { return }
        let text: String = view.text, top = anchor()
        library.leave(id, at: ReadingPlace(top: top.map { TextSpot(at: $0.location, in: text) }, offset: Double((top?.y ?? 0) - view.contentInset.top), cursor: TextSpot(at: tables.isOpen ? tables.location : view.selectedRange.location, in: text)))
    }
}
