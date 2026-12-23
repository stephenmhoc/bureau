import AppKit
import BureauKit
import UniformTypeIdentifiers

/// Draws what `NoteStyler` leaves room for: bullets, checkboxes, a quote's bar and a line across.
nonisolated final class NoteLayoutManager: NSLayoutManager {
    /// The body's size, which the marks follow.
    @MainActor var size: CGFloat = 17
    /// Boxes being ticked: where, and when it began.
    @MainActor var ticks: [Int: TimeInterval] = [:]
    /// Words an agent wrote that I haven't reviewed, in order.
    struct Tint: Equatable, Sendable {
        var range: NSRange
        var agent: String
    }
    @MainActor var tints: [Tint] = []
    /// The images and files the text refers to.
    @MainActor weak var files: NoteFiles?

    override func drawBackground(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        super.drawBackground(forGlyphRange: glyphs, at: origin)
        // Text is only ever drawn on the main thread; AppKit's class doesn't say so.
        nonisolated(unsafe) let me = self
        MainActor.assumeIsolated { me.drawMarks(glyphs, origin) }
    }

    /// Selected text that's hidden takes no room, and would leave a sliver the height of its line.
    override func fillBackgroundRectArray(_ rects: UnsafePointer<NSRect>, count: Int, forCharacterRange range: NSRange, color: NSColor) {
        var seen = UnsafeBufferPointer(start: rects, count: count).filter { $0.width > 1 }
        // A selected table is coloured in by its grid.
        nonisolated(unsafe) let me = self
        let origin = MainActor.assumeIsolated { me.firstTextView?.textContainerOrigin }
        if let storage = textStorage, let origin {
            storage.enumerateAttribute(.noteTable, in: NSIntersectionRange(range, NSRange(location: 0, length: storage.length))) { value, line, _ in
                guard value != nil else { return }
                let row = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: line.location), effectiveRange: nil).offsetBy(dx: origin.x, dy: origin.y)
                seen = seen.flatMap { r -> [NSRect] in
                    guard r.maxY > row.minY, r.minY < row.maxY else { return [r] }
                    return [NSRect(x: r.minX, y: r.minY, width: r.width, height: row.minY - r.minY), NSRect(x: r.minX, y: row.maxY, width: r.width, height: r.maxY - row.maxY)].filter { $0.height > 0.5 }
                }
            }
        }
        if !seen.isEmpty { super.fillBackgroundRectArray(seen, count: seen.count, forCharacterRange: range, color: color) }
    }

    @MainActor private func drawMarks(_ glyphs: NSRange, _ origin: NSPoint) {
        guard let storage = textStorage, glyphs.length > 0 else { return }
        let shown = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let whole = NSRange(location: 0, length: storage.length)
        drawTables(in: shown, origin)
        drawTints(in: shown, origin)
        drawFiles(in: shown, origin)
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

    @MainActor private func drawTables(in shown: NSRange, _ origin: NSPoint) {
        guard let storage = textStorage, let context = NSGraphicsContext.current?.cgContext else { return }
        let view = firstTextView, selection = view?.selectedRange() ?? NSRange()
        let isActive = view?.window?.isKeyWindow == true && view?.window?.firstResponder === view
        let color = isActive ? view?.selectedTextAttributes[.backgroundColor] as? NSColor ?? .selectedTextBackgroundColor : .unemphasizedSelectedTextBackgroundColor
        storage.enumerateAttribute(.noteTable, in: shown) { value, range, _ in
            guard let row = value as? NoteTableRow, let index = row.index, index < row.grid.table.rowCount else { return }
            let line = storage.mutableString.lineRange(for: NSRange(location: range.location, length: 0))
            let top = NSPoint(x: origin.x, y: origin.y + lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: line.location), effectiveRange: nil).minY)
            var table = row.grid.table
            table.start = line.location - (table.line(index).location - table.start)
            let written = tints.filter { NSIntersectionRange($0.range, line).length > 0 }
            row.grid.draw(index, at: top, in: context, selection: selection.length > 0 && selection.location <= table.start && NSMaxRange(selection) >= NSMaxRange(table.contents) ? color.cgColor : nil) { p in
                written.first { NSIntersectionRange($0.range, table.range(p.row, p.column)).length > 0 }.map { NSColor(AgentStyle.tint($0.agent)).cgColor }
            }
            if index == table.rowCount - 1 { row.grid.drawScroller(at: NSPoint(x: top.x, y: top.y - row.grid.lineTop(index)), in: context) }
        }
    }

    /// The first line of the table a place is in, in the text container's coordinates.
    @MainActor func tableTop(at character: Int) -> CGFloat? {
        guard let storage = textStorage, let table = NoteTables.table(at: character, in: storage) else { return nil }
        return lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: table.range.location), effectiveRange: nil).minY
    }

    @MainActor private func drawTints(in shown: NSRange, _ origin: NSPoint) {
        guard !tints.isEmpty, let container = textContainers.first, let length = textStorage?.length else { return }
        for tint in tints where NSIntersectionRange(tint.range, shown).length > 0 && NSMaxRange(tint.range) <= length {
            let glyphs = glyphRange(forCharacterRange: tint.range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, all, _ in
                let part = NSIntersectionRange(all, glyphs)
                guard part.length > 0 else { return }
                let words = self.boundingRect(forGlyphRange: part, in: container), base = line.minY + self.location(forGlyphAt: part.location).y
                MainActor.assumeIsolated {
                    guard words.width > 1, self.textStorage?.attribute(.noteTable, at: self.characterIndexForGlyph(at: part.location), effectiveRange: nil) == nil else { return }
                    // Headings are larger than the text.
                    let font = self.textStorage?.attribute(.font, at: self.characterIndexForGlyph(at: NSMaxRange(part) - 1), effectiveRange: nil) as? NSFont
                    let type = max(self.size * 0.7, min(font?.pointSize ?? self.size, self.size * 2))
                    let rect = NSRect(x: words.minX + origin.x - 1.5, y: base + origin.y - type * 1.02, width: words.width + 3, height: type * 1.4)
                    let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
                    NSColor(AgentStyle.tint(tint.agent)).setFill()
                    shape.fill()
                    NSColor(AgentStyle.color(tint.agent)).withAlphaComponent(0.35).setStroke()
                    shape.stroke()
                }
            }
        }
    }

    // MARK: Images and files

    /// An image's place, in the text container's coordinates: at the top of its line, over any Markdown showing.
    @MainActor func imageRect(at character: Int) -> NSRect? {
        guard let storage = textStorage, character < storage.length, let image = storage.attribute(.noteImage, at: character, effectiveRange: nil) as? NoteImage,
              let shape = files?.shape(image.id) else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: character), effectiveRange: nil)
        return NSRect(x: line.minX, y: (line.minY + NoteImages.margin(size)).rounded(), width: shape.width, height: shape.height)
    }

    /// A file's chip, one for each line its name runs over.
    @MainActor func chips(_ range: NSRange) -> [NSRect] {
        guard let container = textContainers.first else { return [] }
        let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var out: [NSRect] = []
        enumerateLineFragments(forGlyphRange: glyphs) { line, _, _, all, _ in
            let part = NSIntersectionRange(all, glyphs)
            guard part.length > 0 else { return }
            var rect = self.boundingRect(forGlyphRange: part, in: container)
            let base = line.minY + self.location(forGlyphAt: part.location).y
            MainActor.assumeIsolated {
                rect.origin.y = base - self.size * 1.02
                rect.size.height = self.size * 1.4
                if out.isEmpty { rect.origin.x -= NoteImages.symbolRoom(self.size); rect.size.width += NoteImages.symbolRoom(self.size) }
            }
            out.append(rect)
        }
        return out
    }

    @MainActor private func drawFiles(in shown: NSRange, _ origin: NSPoint) {
        guard let storage = textStorage, let files else { return }
        let whole = NSRange(location: 0, length: storage.length)
        storage.enumerateAttribute(.noteImage, in: shown) { value, part, _ in
            var range = part
            _ = storage.attribute(.noteImage, at: part.location, longestEffectiveRange: &range, in: whole)
            guard let image = value as? NoteImage, let rect = imageRect(at: range.location)?.offsetBy(dx: origin.x, dy: origin.y) else { return }
            draw(files.picture(image.id, size: rect.size, scale: NSGraphicsContext.current?.cgContext.ctm.a.magnitude ?? 2), image, in: rect)
            let selected = NSIntersectionRange(files.selection, range).length == range.length
            if selected, firstTextView?.isEditable == true || firstTextView?.window?.firstResponder === firstTextView {
                NSColor.controlAccentColor.withAlphaComponent(files.selection == range ? 0.08 : 0.22).setFill()
                let shape = NSBezierPath(roundedRect: rect, xRadius: Self.radius, yRadius: Self.radius)
                shape.fill()
                NSColor.controlAccentColor.setStroke()
                let ring = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: Self.radius - 1.5, yRadius: Self.radius - 1.5)
                ring.lineWidth = 3
                if files.selection == range { ring.stroke() }
            }
        }
        storage.enumerateAttribute(.noteFile, in: shown) { value, part, _ in
            guard let id = value as? UUID else { return }
            // It can start on a line above what's being drawn.
            var range = part
            _ = storage.attribute(.noteFile, at: part.location, longestEffectiveRange: &range, in: whole)
            for (i, chip) in chips(range).enumerated() { drawChip(chip.offsetBy(dx: origin.x, dy: origin.y), id, isFirst: i == 0) }
        }
    }

    private static let radius: CGFloat = 8

    @MainActor private func draw(_ picture: NoteFiles.Picture, _ image: NoteImage, in rect: NSRect) {
        let shape = NSBezierPath(roundedRect: rect, xRadius: Self.radius, yRadius: Self.radius)
        switch picture {
        case .ready(let drawing, let opaque, _):
            NSGraphicsContext.saveGraphicsState()
            shape.addClip()
            // See-through pictures are nearly always drawn for a white page.
            if !opaque, NSAppearance.currentDrawing().bestMatch(from: [.aqua, .darkAqua]) == .darkAqua {
                NSColor(white: 0.93, alpha: 1).setFill()
                rect.fill()
            }
            drawing.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: [.interpolation: NSImageInterpolation.high.rawValue])
            NSGraphicsContext.restoreGraphicsState()
        case .loading, .failed:
            NSColor(Palette.pill).setFill()
            shape.fill()
        }
        NSColor(Palette.rim).setStroke()
        let rim = NSBezierPath(roundedRect: rect.insetBy(dx: 0.25, dy: 0.25), xRadius: Self.radius, yRadius: Self.radius)
        rim.lineWidth = 0.5
        rim.stroke()
        if case .failed(let why, _) = picture {
            let words = NSMutableAttributedString(string: why + "\n", attributes: [.foregroundColor: NSColor(Palette.muted)])
            words.append(NSAttributedString(string: "Try Again", attributes: [.foregroundColor: NSColor(Palette.textButton)]))
            let centred = NSMutableParagraphStyle()
            centred.alignment = .center
            words.addAttributes([.font: NSFont.systemFont(ofSize: 12), .paragraphStyle: centred], range: NSRange(location: 0, length: words.length))
            let room = NSSize(width: max(1, rect.width - 24), height: rect.height), tall = words.boundingRect(with: room, options: .usesLineFragmentOrigin).height
            if tall < rect.height { words.draw(with: NSRect(x: rect.minX + 12, y: rect.midY - tall / 2, width: room.width, height: tall), options: .usesLineFragmentOrigin) }
            return
        }
        guard let badge = badge(image.id, in: rect) else { return }
        NSColor(white: 0, alpha: 0.62).setFill()
        NSBezierPath(roundedRect: badge.rect, xRadius: badge.rect.height / 2, yRadius: badge.rect.height / 2).fill()
        badge.words.draw(at: NSPoint(x: badge.rect.minX + 8, y: badge.rect.minY + 4))
    }

    /// In an image's corner while it's not on the server yet.
    @MainActor private func badge(_ id: UUID, in rect: NSRect) -> (words: NSAttributedString, rect: NSRect)? {
        func words(_ s: String) -> NSAttributedString { NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]) }
        let choices: [String] = switch files?.state(id) {
        case .waiting?: ["Waiting to upload", "↑"]
        case .uploading?: ["Uploading…", "↑"]
        case .failed(let why)?: [why + "  Retry", "Not uploaded  Retry", "Retry"]
        case .stored?, nil: []
        }
        guard let shortest = choices.last else { return nil }
        let text = words(choices.first { words($0).size().width + 32 < rect.width } ?? shortest), size = text.size()
        return (text, NSRect(x: rect.minX + 8, y: rect.maxY - size.height - 16, width: size.width + 16, height: size.height + 8))
    }

    /// Where a click tries again: the badge, or all of an image that couldn't be loaded.
    @MainActor func retryRect(_ id: UUID, in rect: NSRect) -> NSRect {
        if case .failed? = files?.state(id), let badge = badge(id, in: rect) { return badge.rect.insetBy(dx: -4, dy: -4) }
        return rect
    }

    @MainActor private func drawChip(_ rect: NSRect, _ id: UUID, isFirst: Bool) {
        NSColor(Palette.pill).setFill()
        NSBezierPath(roundedRect: rect, xRadius: rect.height * 0.3, yRadius: rect.height * 0.3).fill()
        guard isFirst else { return }
        let a = files?.record(id), type = a.flatMap { UTType(mimeType: $0.mime) }
        var symbol = "doc", tint = NSColor(Palette.metaIcon)
        if let type {
            if type.conforms(to: .image) { symbol = "photo" } else if type.conforms(to: .audio) { symbol = "waveform" } else if type.conforms(to: .movie) { symbol = "film" }
            else if type.conforms(to: .archive) { symbol = "doc.zipper" } else if type.conforms(to: .pdf) || type.conforms(to: .text) { symbol = "doc.text" }
        }
        switch files?.state(id) {
        case .waiting?, .uploading?: symbol = "arrow.up.circle"
        case .failed?: (symbol, tint) = ("exclamationmark.arrow.circlepath", NSColor(Palette.due))
        default: break
        }
        let style = NSImage.SymbolConfiguration(pointSize: size * 0.72, weight: .medium).applying(.init(paletteColors: [tint]))
        guard let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(style) else { return }
        let room = NoteImages.symbolRoom(size)
        image.draw(in: NSRect(x: rect.minX + (room + size * 0.2 - image.size.width) / 2, y: rect.midY - image.size.height / 2, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    @MainActor func dragImage(_ id: UUID) -> NSImage? {
        guard let files, case .ready(let image, _, _) = files.picture(id, size: files.shape(id), scale: 1) else { return nil }
        return image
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
