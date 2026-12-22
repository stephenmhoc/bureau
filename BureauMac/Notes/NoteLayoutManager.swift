import AppKit
import BureauKit

/// Draws what `NoteStyler` leaves room for: bullets, checkboxes, a quote's bar and a line across.
nonisolated final class NoteLayoutManager: NSLayoutManager {
    /// The body's size, which the marks follow.
    @MainActor var size: CGFloat = 17
    /// Boxes being ticked: where, and when it began.
    @MainActor var ticks: [Int: TimeInterval] = [:]

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        // Text is only ever drawn on the main thread; AppKit's class doesn't say so.
        nonisolated(unsafe) let me = self
        MainActor.assumeIsolated { me.drawMarks(glyphs, origin) }
    }

    @MainActor private func drawMarks(_ glyphs: NSRange, _ origin: NSPoint) {
        guard let storage = textStorage, glyphs.length > 0 else { return }
        let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.noteTableLine, in: shown) { value, range, _ in
            guard let strong = value as? Bool, let container = textContainers.first else { return }
            let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            NSColor(strong ? Palette.checkBorder : Palette.separator).withAlphaComponent(strong ? 0.6 : 1).setFill()
            NSRect(x: origin.x, y: (origin.y + line.maxY - size * 0.12).rounded(), width: container.size.width, height: 1).fill()
        }
        storage.enumerateAttribute(.noteMark, in: shown) { value, range, _ in
            guard let mark = value as? NoteMark else { return }
            // The mark can start above what's being drawn.
            var full = range
            _ = storage.attribute(.noteMark, at: range.location, longestEffectiveRange: &full, in: whole)
            switch mark {
            case .bullet(let level): if let c = markCentre(at: full.location) { drawBullet(level, NSPoint(x: c.x + origin.x, y: c.y + origin.y)) }
            case .check(let done): if let box = checkbox(at: full.location) { drawCheck(done, box.offsetBy(dx: origin.x, dy: origin.y), at: full.location) }
            case .quote: drawQuote(full, shown: range, origin)
            case .rule: drawRule(full.location, origin)
            }
        }
    }

    /// The middle of the space a list mark leaves, level with the middle of the first line's small letters.
    @MainActor private func markCentre(at character: Int) -> NSPoint? {
        guard let storage = textStorage, character < storage.length else { return nil }
        let glyph = glyphIndexForCharacter(at: character)
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil), at = location(forGlyphAt: glyph)
        let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont ?? .systemFont(ofSize: size)
        return NSPoint(x: line.minX + at.x + size * 0.55, y: line.minY + at.y - font.xHeight * 0.55)
    }

    /// The checkbox drawn for the mark starting at a character, in the text container's coordinates.
    @MainActor func checkbox(at character: Int) -> NSRect? {
        guard let c = markCentre(at: character) else { return nil }
        let side = (size * 0.94).rounded()
        return NSRect(x: (c.x - side / 2).rounded(), y: (c.y - side / 2).rounded(), width: side, height: side)
    }

    @MainActor private func drawBullet(_ level: Int, _ c: NSPoint) {
        let r = size * 0.15, box = NSRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)
        NSColor(Palette.metaIcon).set()
        switch level % 3 {
        case 0: NSBezierPath(ovalIn: box).fill()
        case 1:
            let ring = NSBezierPath(ovalIn: box.insetBy(dx: 0.6, dy: 0.6))
            ring.lineWidth = 1.2
            ring.stroke()
        default: NSBezierPath(rect: box.insetBy(dx: r * 0.15, dy: r * 0.15)).fill()
        }
    }

    /// `TodoCheckbox`'s look: a rounded square, filled blue with a tick, which swells inside a pale ring as it's ticked.
    @MainActor private func drawCheck(_ done: Bool, _ rect: NSRect, at character: Int) {
        var scale: CGFloat = 1, ring: CGFloat = 0, filled: CGFloat = done ? 1 : 0
        if let began = ticks[character] {
            let t = CACurrentMediaTime() - began
            let p = min(1, max(0, t / 0.08))
            filled = done ? p : 1 - p
            if done, t < Motion.Pop.swell + Motion.Pop.settle {
                let swelling = t < Motion.Pop.swell
                let u = swelling ? t / Motion.Pop.swell : 1 - (t - Motion.Pop.swell) / Motion.Pop.settle
                let eased = u * u * (3 - 2 * u)
                scale = 1 + (Motion.Pop.scale - 1) * eased
                ring = swelling ? min(1, u / 0.6) : u
            }
        }
        let grow = rect.width * (scale - 1) / 2, box = rect.insetBy(dx: -grow, dy: -grow)
        let blue = NSColor(Palette.blue), radius = box.width * 0.3
        if ring > 0 {
            blue.withAlphaComponent(0.28 * ring).setFill()
            NSBezierPath(roundedRect: box.insetBy(dx: -3, dy: -3), xRadius: radius + 2, yRadius: radius + 2).fill()
        }
        NSColor(Palette.checkFill).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        if filled < 1 {
            NSColor(Palette.checkBorder).setStroke()
            let border = NSBezierPath(roundedRect: box.insetBy(dx: 0.75, dy: 0.75), xRadius: radius - 0.75, yRadius: radius - 0.75)
            border.lineWidth = 1.5
            border.stroke()
        }
        guard filled > 0 else { return }
        blue.withAlphaComponent(filled).setFill()
        NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
        let u = box.width / 16, tick = NSBezierPath()
        tick.move(to: NSPoint(x: box.minX + 4.4 * u, y: box.minY + 8.5 * u))
        tick.line(to: NSPoint(x: box.minX + 7 * u, y: box.minY + 11.2 * u))
        tick.line(to: NSPoint(x: box.minX + 11.8 * u, y: box.minY + 5.1 * u))
        tick.lineWidth = 2 * u
        tick.lineCapStyle = .round
        tick.lineJoinStyle = .round
        NSColor.white.withAlphaComponent(filled).setStroke()
        tick.stroke()
    }

    /// One bar down the whole quote, through the gaps between its lines, ending with its words.
    @MainActor private func drawQuote(_ quote: NSRange, shown: NSRange, _ origin: NSPoint) {
        guard let container = textContainers.first else { return }
        let glyphs = glyphRange(forCharacterRange: shown, actualCharacterRange: nil), last = glyphIndexForCharacter(at: NSMaxRange(quote) - 1)
        var top = CGFloat.greatestFiniteMagnitude, bottom: CGFloat = 0
        enumerateLineFragments(forGlyphRange: glyphs) { line, used, _, range, _ in
            top = min(top, line.minY)
            bottom = max(bottom, NSLocationInRange(last, range) ? used.maxY : line.maxY)
        }
        guard bottom > top else { return }
        NSColor(Palette.checkBorder).withAlphaComponent(0.7).setFill()
        let x = origin.x + container.lineFragmentPadding + size * 0.12
        NSBezierPath(roundedRect: NSRect(x: x, y: origin.y + top, width: 3, height: bottom - top), xRadius: 1.5, yRadius: 1.5).fill()
    }

    @MainActor private func drawRule(_ character: Int, _ origin: NSPoint) {
        guard let container = textContainers.first else { return }
        let line = lineFragmentUsedRect(forGlyphAt: glyphIndexForCharacter(at: character), effectiveRange: nil)
        NSColor(Palette.separator).setFill()
        NSRect(x: origin.x, y: (origin.y + line.midY).rounded(), width: container.size.width, height: 1).fill()
    }
}
