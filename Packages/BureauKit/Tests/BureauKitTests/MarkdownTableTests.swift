import Foundation
import Testing
@testable import BureauKit

/// Tables edited as grids, whose text stays the Markdown it was but for what changed.
struct MarkdownTableTests {
    static let simple = "| a | b |\n|---|---|\n| c | d |\n"

    private func table(_ s: String, at: Int = 0) throws -> MarkdownTable { try #require(MarkdownTable(s, at: at)) }
    private func apply(_ e: TextEdit?, to s: String) -> String { e.map { (s as NSString).replacingCharacters(in: $0.range, with: $0.text) } ?? s }
    private func cells(_ t: MarkdownTable) -> [[String]] { (0..<t.rowCount).map { r in (0..<t.columns).map { t.text(r, $0) } } }
    private func words(_ s: String, _ r: NSRange) -> String { (s as NSString).substring(with: r) }

    @Test func findsTheTableAPlaceIsIn() throws {
        let s = "before\n" + Self.simple + "after | not"
        for at in 7...(7 + 29) { #expect(MarkdownTable(s, at: at)?.range == NSRange(location: 7, length: 30), "\(at)") }
        for at in [0, 6, 37, 40] { #expect(MarkdownTable(s, at: at) == nil, "\(at)") }
        let t = try table(s, at: 20)
        #expect(cells(t) == [["a", "b"], ["c", "d"]])
        #expect(words(s, t.range(1, 1)) == "d" && words(s, t.line(1)) == "| c | d |" && words(s, t.line(nil)) == "|---|---|")
        #expect(words(s, t.contents).hasSuffix("d |"))
        #expect(MarkdownTable("| a |\n| b |\n", at: 0) == nil)
        #expect(MarkdownTable("| a |\n|  |\n", at: 0) == nil)
        #expect(MarkdownTable("| a |\n|:-:|", at: 11)?.rowCount == 1)
        #expect(MarkdownTable("", at: 0) == nil)
    }

    @Test(arguments: ["\n", "\r\n"]) func notInCode(eol: String) throws {
        let t = Self.simple, s = ("```\n" + t + "```\n" + t).replacingOccurrences(of: "\n", with: eol)
        let second = (s as NSString).range(of: "| a", options: .backwards).location
        #expect(MarkdownTable(s, at: 8) == nil)
        #expect(try cells(table(s, at: second)) == [["a", "b"], ["c", "d"]])
        #expect(MarkdownTable.inserting(in: s, at: NSRange(location: 8, length: 0)) == nil)
    }

    @Test func readsWhatOthersWrite() throws {
        let s = "|a|b|c\n|:--|:-:|--:\n| one\n||two||four|\n|  \\| x \\\\| 日本 |  \n|"
        let t = try table(s)
        #expect(cells(t) == [["a", "b", "c", ""], ["one", "", "", ""], ["", "two", "", "four"], ["| x \\\\", "日本", "", ""], ["", "", "", ""]])
        #expect((0..<4).map(t.alignment) == [.left, .center, .right, .automatic])
        #expect(words(s, t.range(1, 0)) == "one" && words(s, t.range(3, 1)) == "日本")
    }

    /// Whatever the line looks like, only the cell changes.
    @Test(arguments: [
        ("| a | b |", 0, "x", "| x | b |"), ("|a|b|", 1, "x", "|a|x|"), ("| a   |  b  |  ", 0, "long", "| long   |  b  |  "),
        ("| a | b", 1, "x", "| a | x"), ("| a | b", 1, "", "| a |  "), ("| a", 1, "x", "| a| x |"), ("||b|", 0, "x", "| x |b|"),
        ("|  | b |", 0, "x", "| x | b |"), ("| a | b |", 0, "", "|  | b |"), ("| a |", 1, "", "| a |"), ("|a|b|", 0, "x\\", "|x\\ |b|"),
        ("| a | b |", 0, "p|q\nr", "| p\\|q<br>r | b |"),
    ]) func settingACell(row: String, column: Int, new: String, now: String) throws {
        let s = "| h | h |\n|---|---|\n" + row + "\n| last | one\n", t = try table(s), e = t.setting(.init(1, column), to: new)
        let out = apply(e, to: s)
        #expect(out == s.replacingOccurrences(of: row + "\n", with: now + "\n"))
        #expect(try table(out).text(1, column) == new)
        #expect(try table(out).text(1, 1 - column) == t.text(1, 1 - column))
        if let e { #expect(e.range.location >= t.line(1).location && NSMaxRange(e.range) <= NSMaxRange(t.line(1))) }
    }

    @Test func settingTheSameWordsChangesNothing() throws {
        let s = "| a <BR/> b |\n|---|\n| \\| |\n", t = try table(s)
        #expect(t.text(1, 0) == "|" && t.setting(.init(1, 0), to: "|") == nil)
        #expect(t.text(0, 0) == "a \n b")
        // An emoji whose halves are shared with the one it replaces isn't split.
        let faces = "| 😀 |\n|---|\n", e = try #require(try table(faces).setting(.init(0, 0), to: "😁"))
        #expect(e.text == "😁" && e.range.length == 2)
    }

    @Test func placesGoBothWays() throws {
        let s = "| h | i |\n|---|---|\n| a\\|b<br>c |  |\n", t = try table(s), p = MarkdownTable.Place(1, 0)
        for offset in 0...5 {
            let at = t.location(p, offset: offset)
            #expect(t.cell(at: at).place == p && t.cell(at: at).offset == offset, "\(offset)")
        }
        #expect(words(s, NSRange(location: t.location(p, offset: 4), length: 1)) == "c")
        #expect(t.cell(at: t.range(1, 1).location).place == .init(1, 1))
        #expect(t.cell(at: 0).place == .init(0, 0) && t.cell(at: NSMaxRange(t.contents)).place == .init(1, 1))
    }

    /// What's typed in a cell comes back, backslashes too, and its row keeps its cells.
    @Test func aBackslashBeforeAPipeIsKept() throws {
        let s = "| h | i |\n|---|---|\n| a | z |\n", t = try table(s), p = MarkdownTable.Place(1, 0)
        func check(_ words: String) throws {
            let out = apply(t.setting(p, to: words), to: s), now = try table(out)
            #expect(now.text(p) == words, "\(words)")
            #expect(now.columns == 2 && now.text(1, 1) == "z", "\(words)")
            for offset in 0...words.utf16.count { #expect(now.cell(at: now.location(p, offset: offset)).offset == offset, "\(words) at \(offset)") }
        }
        #expect(apply(t.setting(p, to: "grep a\\|b"), to: s).contains("| grep a\\\\\\|b | z |"))
        // Also a pipe with an accent on it.
        for words in ["\\|", "\\\\|", "a\\\\\\|b", "`a\\|b`", "|\u{301}", "\\|\\|", "a|\\b", "x\\"] { try check(words) }
        var random = SystemRandomNumberGenerator()
        for _ in 0..<500 { try check("a" + String((0..<Int.random(in: 1...8, using: &random)).map { _ in "\\|\\|b\n".randomElement(using: &random)! }) + "c") }
    }

    @Test func rows() throws {
        let s = "x\n| a | b |\n|---|---|\n| c | d |\n| e | f |", t = try table(s, at: 3)
        #expect(apply(t.insertingRow(at: 1), to: s) == "x\n| a | b |\n|---|---|\n|  |  |\n| c | d |\n| e | f |")
        #expect(apply(t.insertingRow(at: 3), to: s) == s + "\n|  |  |")
        #expect(apply(t.insertingRow(at: 0), to: s) == "x\n|  |  |\n|---|---|\n| a | b |\n| c | d |\n| e | f |")
        #expect(apply(t.deletingRow(1), to: s) == "x\n| a | b |\n|---|---|\n| e | f |")
        #expect(apply(t.deletingRow(2), to: s) == "x\n| a | b |\n|---|---|\n| c | d |")
        #expect(apply(t.deletingRow(0), to: s) == "x\n| c | d |\n|---|---|\n| e | f |")
        #expect(apply(t.movingRow(2, to: 1), to: s) == "x\n| a | b |\n|---|---|\n| e | f |\n| c | d |")
        #expect(apply(t.movingRow(0, to: 1), to: s) == "x\n| c | d |\n|---|---|\n| a | b |\n| e | f |")
        #expect(try apply(table("| a |\n|---|\nb").deletingRow(0), to: "| a |\n|---|\nb") == "\nb")
        #expect(t.movingRow(1, to: 1) == nil && t.movingRow(1, to: 3) == nil)
    }

    @Test func columns() throws {
        let s = "| a | b |\n| :-- | --: |\n| c | d\n| e |\n", t = try table(s)
        #expect(apply(t.insertingColumn(at: 1), to: s) == "| a |  | b |\n| :-- | --- | --: |\n| c |  | d\n| e |  |\n")
        #expect(apply(t.insertingColumn(at: 2), to: s) == "| a | b |  |\n| :-- | --: | --- |\n| c | d|  |\n| e |\n")
        #expect(apply(t.deletingColumn(1), to: s) == "| a |\n| :-- |\n| c \n| e |\n")
        #expect(apply(t.deletingColumn(0), to: s) == "| b |\n| --: |\n| d\n|  |\n")
        let moved = apply(t.movingColumn(0, to: 1), to: s)
        #expect(try cells(table(moved)) == [["b", "a"], ["d", "c"], ["", "e"]])
        #expect(try table(moved).alignment(0) == .right && table(moved).alignment(1) == .left)
        #expect(apply(t.aligning(0, .center), to: s) == s.replacingOccurrences(of: ":--", with: ":-:"))
        #expect(apply(t.aligning(0, .automatic), to: s) == s.replacingOccurrences(of: ":--", with: "---"))
        // The dashes had too few cells for a table anywhere else.
        let short = "| a | b |\n|---|\n"
        #expect(try apply(table(short).aligning(1, .right), to: short) == "| a | b |\n|---|--:|\n")
        let one = "| a |\n|---|\n"
        #expect(try apply(table(one).deletingColumn(0), to: one) == "\n")
    }

    /// Every operation leaves a table, the untouched lines as they were, and line endings alone.
    @Test func everyOperationLeavesATable() throws {
        let rows = ["| a | b |", "|:-:|---|", "|c|", "| d | e | f |", "  | g | h"]
        for eol in ["\n", "\r\n"] {
            for closing in [eol, eol + "after", ""] {
                let s = "before" + eol + rows.joined(separator: eol) + closing, t = try table(s, at: 10)
                var edits = [t.aligning(2, .left), t.convertingToText(), t.deleting(), t.filling([["1", "2"], ["3", "4"]], at: .init(3, 2))]
                for i in 0...4 { edits += [t.insertingRow(at: i), t.deletingRow(i)]; for j in 0..<4 { edits.append(t.movingRow(i, to: j)) } }
                for i in 0...3 { edits.append(t.insertingColumn(at: i)); for j in 0..<3 { edits.append(t.movingColumn(i, to: j)) } }
                for i in 0..<3 { edits.append(t.deletingColumn(i)) }
                for (n, e) in edits.enumerated() {
                    guard let e else { continue }
                    let out = apply(e, to: s)
                    #expect(out.hasPrefix("before" + eol) && out.hasSuffix(closing), "\(n)")
                    if eol == "\r\n" { #expect(!out.replacingOccurrences(of: "\r\n", with: "").contains("\n"), "\(n)") }
                    if ![1, 2].contains(n) {
                        let now = try table(out, at: 10)
                        #expect(NSMaxRange(now.contents) == out.utf16.count - closing.utf16.count, "\(n)")
                    }
                }
            }
        }
    }

    @Test func fillingAddsRowsAndColumns() throws {
        let s = Self.simple, t = try table(s)
        let out = apply(t.filling([["1", "2"], ["3"], ["4", "5"]], at: .init(1, 1)), to: s)
        #expect(out == "| a | b |  |\n|---|---|---|\n| c | 1 | 2 |\n|  | 3 |  |\n|  | 4 | 5 |\n")
    }

    @Test func pastedBlocks() {
        #expect(MarkdownTable.block(from: "one line\n") == nil && MarkdownTable.block(from: "a | b") == nil)
        #expect(MarkdownTable.block(from: "a\tb\r\nc\t\n") == [["a", "b"], ["c", ""]])
        #expect(MarkdownTable.block(from: "a\n\nb\n") == [["a"], ["b"]])
        #expect(MarkdownTable.block(from: "\"two\nlines\"\t\"he said \"\"hi\"\"\"\n\"quoted\" words\tb") == [["two\nlines", "he said \"hi\""], ["\"quoted\" words", "b"]])
        #expect(MarkdownTable.block(from: Self.simple) == [["a", "b"], ["c", "d"]])
    }

    @Test func insertingOne() throws {
        let empty = "|  |  |\n| --- | --- |\n|  |  |\n"
        func insert(_ s: String, _ at: Int) throws -> String {
            let made = try #require(MarkdownTable.inserting(in: s, at: NSRange(location: at, length: 0))), out = apply(made.edit, to: s)
            #expect(try table(out, at: made.start).start == made.start)
            #expect(try table(out, at: made.start).cell(at: #require(made.edit.selection).location).place == .init(0, 0))
            return out
        }
        #expect(try insert("", 0) == empty)
        #expect(try insert("one\n\ntwo", 4) == "one\n" + empty + "\ntwo")
        #expect(try insert("one\ntwo", 1) == "one\n\n" + empty + "\ntwo")
        #expect(try insert("a\r\nb", 0).replacingOccurrences(of: "\r\n", with: "").contains("\n") == false)
        // From inside a table it goes under it, and stays another table.
        #expect(try insert(Self.simple, 3) == Self.simple.dropLast() + "\n\n" + empty + "\n")
        #expect(try insert(Self.simple, 30) == Self.simple + "\n" + empty)
    }

    @Test func aCellIsFollowedThroughChanges() throws {
        let s = "| k | v |\n|---|---|\n| a | 1 |\n| b | 2 |\n| c | 3 |\n", t = try table(s), b = MarkdownTable.Place(2, 1)
        func follow(_ now: String, _ p: MarkdownTable.Place = b) throws -> MarkdownTable.Place? {
            var at = t.location(p, offset: 0)
            for e in TextEdit.edits(from: s, to: now) { at = at <= e.range.location ? at : at >= NSMaxRange(e.range) ? at + e.text.utf16.count - e.range.length : e.range.location + min(at - e.range.location, e.text.utf16.count) }
            return try table(now, at: min(at, now.utf16.count - 1)).place(of: p, in: t, near: at)
        }
        #expect(try follow(s) == b)
        #expect(try follow("| k | v |\n|---|---|\n| z | 0 |\n| a | 1 |\n| b | 2 |\n| c | 3 |\n") == .init(3, 1))
        #expect(try follow("| k | v |\n|---|---|\n| c | 3 |\n| a | 1 |\n| b | 2 |\n") == .init(3, 1))
        #expect(try follow("| k | n | v |\n|---|---|---|\n| a |  | 1 |\n| b |  | 2 |\n| c |  | 3 |\n") == .init(2, 2))
        #expect(try follow("| k | v |\n|---|---|\n| a | 1 |\n| b | two |\n| c | 3 |\n") == b)
        #expect(try follow("| k | v |\n|---|---|\n| a | 1 |\n| c | 3 |\n") == nil)
        #expect(try follow("| k |\n|---|\n| a |\n| b |\n| c |\n") == nil)
    }

    @Test func aTableIsKeptWhole() {
        func protect(_ s: String, _ range: NSRange, _ new: String) -> String {
            let e = MarkdownTable.protecting(s as NSString, range, new) { at in MarkdownTable(s, at: at).flatMap { at < NSMaxRange($0.range) || $0.length == $0.contents.length ? $0.range : nil } }
            return (s as NSString).replacingCharacters(in: e?.range ?? range, with: e?.text ?? new)
        }
        let t = Self.simple
        #expect(protect("one\n" + t, NSRange(location: 1, length: 3), "") == "o\n" + t)
        #expect(protect("one\n" + t, NSRange(location: 0, length: 4), "") == t)
        #expect(protect(t, NSRange(location: 5, length: 0), "x") == t.dropLast() + "\n\nx\n")
        #expect(protect(t, NSRange(location: 30, length: 0), "x") == t + "\nx")
        #expect(protect(t + "\nmore", NSRange(location: 30, length: 0), "x") == t + "\nx\nmore")
        #expect(protect(t, NSRange(location: 30, length: 0), "\n") == t + "\n")
        #expect(protect(t + "more", NSRange(location: 30, length: 0), "x") == t + "xmore")
        #expect(protect("one", NSRange(location: 1, length: 1), "") == "oe")
        // Deleting a word at a time, or a line, stops at the table.
        let row = (t as NSString).range(of: "d |\n")
        #expect(protect(t + "below", row, "") == t + "below")
        #expect(protect(t + "below", NSRange(location: row.location, length: 6), "") == t + "low")
        #expect(protect("above\n" + t, NSRange(location: 5, length: 5), "") == "above\n" + t)
        #expect(protect("above\n" + t, NSRange(location: 3, length: 7), "") == "abo\n" + t)
        // An empty line after it goes, and what's found in a cell can be replaced, even in a row that isn't closed.
        #expect(protect(t + "\nbelow", NSRange(location: 29, length: 1), "") == t + "below")
        #expect(protect("| a |\n|---|\n| c", NSRange(location: 14, length: 1), "x") == "| a |\n|---|\n| x")
        // Another table stays another one, and Windows line endings stay what they are.
        #expect(protect(t, NSRange(location: 30, length: 0), t) == t + "\n" + t)
        #expect(protect(t, NSRange(location: 0, length: 0), "x\r\n") == "x\r\n" + t)
        #expect(protect("| a |\r\n|---|\r\n", NSRange(location: 14, length: 0), "x") == "| a |\r\n|---|\r\n\r\nx")
        #expect(protect("one\r\n| a |\r\n|---|\r\n", NSRange(location: 5, length: 12), "") == "one\r\n\r\n")
    }

    @Test func spacesOfOtherKindsAreTheCellsOwn() throws {
        let s = "| \u{A0}hello | \u{3000} |\n|---|---|\n"
        #expect(try apply(table(s).setting(.init(0, 0), to: "world"), to: s) == "| world | \u{3000} |\n|---|---|\n")
        #expect(try table(s).text(0, 0) == "\u{A0}hello" && words(s, table(s).range(0, 0)) == "\u{A0}hello")
    }

    @Test func richTextIsReadForCells() throws {
        #expect(MarkdownTable.block(from: " \n ") == nil)
        let table = try #require(RichText(html: Data("<table><tr><td>a | b</td><td>c<br>d</td></tr><tr><td></td><td><b>e</b></td></tr></table>".utf8)))
        #expect(table.tableCells == [["a | b", "c\nd"], ["", "**e**"]])
        let words = try #require(RichText(html: Data("<h2>One</h2><p>two <i>three</i></p><ul><li>four</li></ul>".utf8)))
        #expect(words.tableCells == nil && words.cellWords() == "One\ntwo *three*\n• four")
    }

    @Test func aRowThatEndsInABackslashKeepsItsCells() throws {
        let s = "| a | b |\n|---|---|\n| c\\\n| d | e\\\n", t = try table(s)
        #expect(try cells(table(apply(t.setting(.init(1, 1), to: "x"), to: s)))[1] == ["c\\", "x"])
        #expect(try cells(table(apply(t.insertingColumn(at: 2), to: s)))[2] == ["d", "e\\", ""])
        #expect(try cells(table(apply(t.movingColumn(1, to: 0), to: s)))[2] == ["e\\", "d"])
    }

    /// Any table at all, however it's written: typing changes only its cell, and a command only what it says.
    @Test func whateverTheTable() {
        let bits = ["a", "b", " ", "\\", "\\|", "\\\\", "*", "`", "<br>", "<BR/>", "😀", "e\u{301}", "\u{A0}x", "x y", "-", ":", "", "\t"]
        let typed = ["a", "b", " ", "\\", "|", "\n", "*", "`", "<br>", "😀", "\u{A0}x", "x y", "-", "\\|", "\t", "\r\n"]
        func random(_ n: Int) -> Int { Int.random(in: 0..<max(1, n)) }
        for _ in 0..<3000 {
            let eol = random(4) == 0 ? "\r\n" : "\n", columns = 1 + random(4), indent = random(5) == 0 ? "  " : ""
            func line(_ cells: [String]) -> String { indent + "|" + cells.map { random(3) == 0 ? $0 : " \($0) " }.joined(separator: "|") + (random(5) == 0 ? "" : "|") }
            var lines = (0..<(1 + random(4))).map { i in line((0..<(i == 0 || random(4) > 0 ? columns : 1 + random(columns))).map { _ in (0..<random(4)).map { _ in bits.randomElement()! }.joined() }) }
            lines.insert(line((0..<columns).map { _ in ["---", ":--", "--:", ":-:"].randomElement()! }), at: 1)
            let before = random(2) == 0 ? "" : "text" + eol + eol, after = ["", eol, eol + eol + "after"].randomElement()!
            var text = before + lines.joined(separator: eol) + after
            guard var t = MarkdownTable(text, at: before.utf16.count) else { continue }
            let p = MarkdownTable.Place(random(t.rowCount), random(t.columns))
            let field = NSMutableString(string: t.text(p))
            for _ in 0..<(1 + random(5)) {
                let at = random(field.length + 1)
                field.insert(typed.randomElement()!, at: at < field.length ? field.rangeOfComposedCharacterSequence(at: at).location : at)
                guard let e = t.setting(p, to: field as String) else { continue }
                var expected = cells(t)
                expected[p.row][p.column] = MarkdownTable.decoded(MarkdownTable.encoded(field as String))
                let was = text
                text = apply(e, to: text)
                guard let now = MarkdownTable(text, at: before.utf16.count), cells(now) == expected, text.hasPrefix(before), text.hasSuffix(after) else {
                    Issue.record("\((field as String).debugDescription) at \(p) in \(was.debugDescription) gave \(text.debugDescription)")
                    break
                }
                t = now
            }
            let grid = cells(t), row = random(t.rowCount), to = random(t.rowCount), column = random(t.columns), across = random(t.columns)
            func check(_ what: String, _ e: TextEdit?, _ change: (inout [[String]]) -> Void) {
                var expected = grid
                change(&expected)
                guard let e else { return }
                let now = MarkdownTable(apply(e, to: text), at: before.utf16.count).map(cells)
                #expect(now == expected.map { Array($0.prefix(now?[0].count ?? 0)) }, "\(what) in \(text.debugDescription), row \(row) to \(to), column \(column) to \(across)")
            }
            check("adding a row", t.insertingRow(at: row)) { $0.insert(Array(repeating: "", count: t.columns), at: row) }
            if t.rowCount > 1 { check("deleting a row", t.deletingRow(row)) { $0.remove(at: row) } }
            check("moving a row", t.movingRow(row, to: to)) { $0.insert($0.remove(at: row), at: to) }
            check("adding a column", t.insertingColumn(at: column)) { for i in $0.indices { $0[i].insert("", at: column) } }
            if t.columns > 1 { check("deleting a column", t.deletingColumn(column)) { for i in $0.indices { $0[i].remove(at: column) } } }
            check("moving a column", t.movingColumn(column, to: across)) { for i in $0.indices { $0[i].insert($0[i].remove(at: column), at: across) } }
        }
    }

    /// Longer than anyone's, and still nothing to wait for.
    @Test func aLargeTableIsQuick() throws {
        let s = "| a | b | c | d |\n|---|---|---|---|\n" + String(repeating: "| some words | and more of them | 12 | the end |\n", count: 1000), t = try table(s)
        let d = ContinuousClock().measure { for i in 1...10 { _ = MarkdownTable(s, at: 40)?.setting(.init(i, 1), to: "x") } }
        #expect(d < .seconds(2), "\(d) for ten")
        #expect(t.rowCount == 1001)
    }

    /// Typing at the end of a cell adds just that, so a run of it is one step to undo; and the table is known again without the
    /// whole note being read.
    @Test func typingAtACellsEndAddsOnlyWhatWasTyped() throws {
        let s = "x\n| aa | b |\n|---|---|\n| c | d |\n", t = try #require(MarkdownTable(s, at: 4))
        let edit = try #require(t.setting(.init(0, 0), to: "aaa"))
        #expect(edit.range == NSRange(location: 6, length: 0) && edit.text == "a")
        let after = try #require(t.applying(edit, to: s as NSString))
        #expect(after.text(0, 0) == "aaa" && after.start == t.start && after.rowCount == 2)
    }
}
