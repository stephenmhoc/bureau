import BureauKit
import SwiftUI

/// Formatted text on the pasteboard, as a note can hold it. HTML says what words are, so it's used where there is any; RTF only
/// says how they look, and what's larger or bold is worked out from that.
@MainActor
enum RichPaste {
    /// nil when the plain text beside it is the better one.
    static func read(html: Data?, rtf: Data?) -> RichText? {
        if let html { return RichText(html: html) }
        guard let rtf, rtf.count < 3 << 20, let text = try? NSAttributedString(data: rtf, options: [.documentType: NSAttributedString.DocumentType.rtf], documentAttributes: nil) else { return nil }
        return read(text)
    }

    private static func isBold(_ f: PlatformFont) -> Bool {
        #if os(macOS)
        f.fontDescriptor.symbolicTraits.contains(.bold)
        #else
        f.fontDescriptor.symbolicTraits.contains(.traitBold)
        #endif
    }

    private static func isItalic(_ f: PlatformFont) -> Bool {
        #if os(macOS)
        f.fontDescriptor.symbolicTraits.contains(.italic)
        #else
        f.fontDescriptor.symbolicTraits.contains(.traitItalic)
        #endif
    }

    private static func isMono(_ f: PlatformFont) -> Bool {
        #if os(macOS)
        let says = f.fontDescriptor.symbolicTraits.contains(.monoSpace)
        #else
        let says = f.fontDescriptor.symbolicTraits.contains(.traitMonoSpace)
        #endif
        return says || ["mono", "menlo", "courier", "consolas"].contains { f.fontName.lowercased().contains($0) }
    }

    static func read(_ text: NSAttributedString) -> RichText? {
        let s = text.string as NSString, whole = NSRange(location: 0, length: s.length)
        // The size most of it is in is the text's, and what's larger is a heading. All in type for code, it's from an editor.
        var sizes: [CGFloat: Int] = [:], isCode = true
        text.enumerateAttribute(.font, in: whole) { value, r, _ in
            guard !s.substring(with: r).allSatisfy(\.isWhitespace) else { return }
            let font = value as? PlatformFont
            sizes[font?.pointSize ?? 12, default: 0] += r.length
            if font.map(isMono) != true { isCode = false }
        }
        guard !isCode, let body = sizes.max(by: { ($0.value, -$0.key) < ($1.value, -$1.key) })?.key else { return nil }

        var blocks: [RichText.Block] = [], at = 0, counts: [Int] = []
        #if os(macOS)
        var table: (id: ObjectIdentifier, rows: [Int: [Int: [RichText.Run]]])?
        func endTable() {
            guard let rows = table?.rows.sorted(by: { $0.key < $1.key }).map(\.value) else { return }
            table = nil
            let columns = min(50, (rows.flatMap(\.keys).max() ?? 0) + 1)
            blocks.append(RichText.Block(.table(rows.map { row in (0..<columns).map { row[$0] ?? [] } })))
        }
        #endif
        while at < s.length {
            var end = 0, contents = 0
            s.getParagraphStart(nil, end: &end, contentsEnd: &contents, for: NSRange(location: at, length: 0))
            let line = NSRange(location: at, length: contents - at), paragraph = text.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
            at = end
            var runs: [RichText.Run] = [], largest: CGFloat = 0, isAllBold = true
            text.enumerateAttributes(in: line) { a, r, _ in
                let words = s.substring(with: r).replacingOccurrences(of: "\u{FFFC}", with: "").replacingOccurrences(of: "\u{A0}", with: " "), font = a[.font] as? PlatformFont
                guard !words.isEmpty else { return }
                let link = (a[.link] as? URL)?.absoluteString ?? a[.link] as? String
                let style = RichText.Style(bold: font.map(isBold) ?? false, italic: font.map(isItalic) ?? false, strike: (a[.strikethroughStyle] as? Int ?? 0) != 0,
                                           code: font.map(isMono) ?? false, link: RichText.safe(link))
                if !words.allSatisfy(\.isWhitespace) {
                    largest = max(largest, font?.pointSize ?? body)
                    if !style.bold { isAllBold = false }
                }
                runs.append(RichText.Run(words, style))
            }
            #if os(macOS)
            if let cell = paragraph?.textBlocks.lazy.compactMap({ $0 as? NSTextTableBlock }).first {
                if table?.id != ObjectIdentifier(cell.table) { endTable(); table = (ObjectIdentifier(cell.table), [:]) }
                let was = table?.rows[cell.startingRow]?[cell.startingColumn] ?? []
                table?.rows[cell.startingRow, default: [:]][cell.startingColumn] = was + (was.isEmpty ? [] : [RichText.Run(" ")]) + runs
                continue
            }
            endTable()
            #endif
            guard largest > 0 else { blocks.append(RichText.Block(.text)); continue }
            let words = runs.map(\.text).joined(), lists = paragraph?.textLists ?? []
            var kind = RichText.Kind.text
            // How many items there have been at each level.
            counts = lists.isEmpty ? [] : Array(counts.prefix(lists.count))
            while counts.count < lists.count { counts.append(min(max(lists[counts.count].startingItemNumber, 0), 999_999) - 1) }
            if !lists.isEmpty { counts[lists.count - 1] += 1 }
            // The mark is in the text, between tabs, or else only in the paragraph's style.
            if let mark = words.prefixMatch(of: /\t?([^\t]{1,8})\t/), !lists.isEmpty || mark.output.1.wholeMatch(of: /[•◦▪‣⁃·∙*-]|\d{1,6}[.)]/) != nil {
                let sign = String(mark.output.1), number = Int(sign.prefix { $0.isNumber })
                let format = lists.last?.markerFormat
                kind = .item(format == .check || "✓✔☑".contains(sign) ? .check(true) : format == .box || sign == "☐" ? .check(false) : number.map { .number($0) } ?? .bullet, level: max(0, lists.count - 1))
                var drop = mark.output.0.count
                while drop > 0, !runs.isEmpty {
                    let n = min(drop, runs[0].text.count)
                    runs[0].text.removeFirst(n)
                    drop -= n
                    if runs[0].text.isEmpty { runs.removeFirst() }
                }
            } else if let list = lists.last {
                let isNumber = [.decimal, .lowercaseRoman, .uppercaseRoman, .lowercaseAlpha, .uppercaseAlpha, .lowercaseLatin, .uppercaseLatin].contains(list.markerFormat)
                kind = .item(list.markerFormat == .check ? .check(true) : list.markerFormat == .box ? .check(false) : isNumber ? .number(max(0, counts[lists.count - 1])) : .bullet, level: lists.count - 1)
            } else if words.count < 150 {
                let scale = largest / body
                if scale >= 1.6 { kind = .heading(1) } else if scale >= 1.3 { kind = .heading(2) } else if scale >= 1.1, isAllBold { kind = .heading(3) }
            }
            blocks.append(RichText.Block(kind, runs, isApart: (paragraph?.paragraphSpacing ?? 0) + (paragraph?.paragraphSpacingBefore ?? 0) > 0))
        }
        #if os(macOS)
        endTable()
        #endif
        let rich = RichText(blocks)
        return rich.isPlain ? nil : rich
    }
}
