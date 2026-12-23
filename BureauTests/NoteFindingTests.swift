import BureauCore
import BureauEngine
import BureauKit
import Foundation
import PDFKit
import SwiftUI
import Testing
import UIKit
@testable import Bureau

/// Finding a note again: by searching, where it was left, by its tags; and a note on its way out.
@Suite(.serialized) @MainActor
struct NoteFindingTests {
    let library: Library
    let model: ScreenModel
    let window: UIWindow
    private static let long = (1...150).map { "Line \($0) of the log." }.joined(separator: "\n\n")

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window = UIWindow(windowScene: scene)
    }

    /// The open note's page on screen, as `NoteScreen` puts it there.
    private func show() throws -> NoteEditor {
        let editor = try #require(model.note), controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        editor.page.covered = UIEdgeInsets(top: 110, left: 0, bottom: 34, right: 0)
        editor.page.frame = controller.view.bounds
        controller.view.addSubview(editor.page)
        controller.view.layoutIfNeeded()
        return editor
    }

    /// Where some words are, down from the top of what's in sight.
    private func place(of words: String, in e: NoteEditor) throws -> CGFloat {
        let r = (e.view.text as NSString).range(of: words), at = try #require(e.view.position(from: e.view.beginningOfDocument, offset: r.location))
        return e.view.caretRect(for: at).minY - e.view.contentOffset.y - e.view.contentInset.top
    }

    private func settled(_ e: NoteEditor) async throws {
        for _ in 0..<100 where e.arrival != nil { try await Task.sleep(for: .milliseconds(30)) }
        #expect(e.arrival == nil)
    }

    @Test func aSearchResultOpensAtItsFirstMatchWithoutTheKeyboard() async throws {
        let id = try #require(library.addNote("Log", body: Self.long + "\n\n| a | b |\n|---|---|\n| x | The **Lifeboat** |\n\n" + Self.long))
        model.go(to: .notes)
        model.openNote(id, finding: SearchWords("lifeb"))
        let e = try show()
        try await settled(e)
        let y = try place(of: "| x |", in: e)
        #expect(y > 0 && y < e.view.bounds.height - 144, "\(y)")
        #expect(!e.view.isFirstResponder)
        #expect(e.view.findInteraction?.searchText == "Lifeb")
        // The cell it's in is lit, and the cursor isn't among the table's marks.
        #expect(NoteTables.cell(at: (e.view.text as NSString).range(of: "Lifeboat").location, in: e.view.textStorage)?.grid.found == .init(1, 1))
        #expect(e.tableRange(at: e.view.selectedRange.location) == nil)
        // Again, in the note that's open already, and once more before it got there: only one is lit.
        model.reveal(note: id, finding: SearchWords("line 7 of"))
        try await Task.sleep(for: .milliseconds(60))
        model.reveal(note: id, finding: SearchWords("line 9 of"))
        try await settled(e)
        #expect(e.view.subviews.count { $0.accessibilityIdentifier == "match" && $0.frame.width > 10 } == 1)
        let again = try place(of: "Line 9 of", in: e)
        #expect(again > 0 && again < e.view.bounds.height / 2, "\(again)")
        try await Task.sleep(for: .milliseconds(1800))
        #expect(!e.view.subviews.contains { $0.accessibilityIdentifier == "match" })
    }

    /// UIKit sets a size from before the text was laid out, which would clamp the page to its top.
    @Test func aLongNoteCanAlwaysBeScrolled() async throws {
        model.openNote(try #require(library.addNote("Log", body: Self.long)))
        let e = try show()
        try await Task.sleep(for: .milliseconds(200))
        e.view.contentSize = CGSize(width: e.view.bounds.width, height: 157)
        #expect(e.view.contentSize.height > e.view.bounds.height)
    }

    @Test func aSearchResultScrollsTheNoteBeingWritten() async throws {
        let id = try #require(library.addNote("Log", body: Self.long))
        model.go(to: .notes)
        model.openNote(id)
        let e = try show()
        e.page.focus(e.view)
        try await Task.sleep(for: .milliseconds(300))
        model.reveal(note: id, finding: SearchWords("line 99 of"))
        try await settled(e)
        let y = try place(of: "Line 99 of", in: e)
        #expect(y > 0 && y < e.view.bounds.height / 2, "\(y)")
    }

    @Test func aNoteReopensWhereItWasLeft() async throws {
        let id = try #require(library.addNote("Log", body: Self.long))
        model.openNote(id)
        var e = try show()
        try await Task.sleep(for: .milliseconds(200))
        e.view.selectedRange = NSRange(location: (e.view.text as NSString).range(of: "Line 95").location, length: 0)
        for _ in 0..<5 { e.restore(.init(location: (e.view.text as NSString).range(of: "Line 90").location, y: e.view.contentInset.top - 3), at: (e.view.text as NSString).range(of: "Line 90").location) }
        #expect(abs(try place(of: "Line 90", in: e) + 3) < 2)
        model.closeNote()
        // Another device adds to its start meanwhile.
        let session = try #require(library.noteSession(id))
        session.edit(text: "New\n\nlines\n\n" + session.text)
        session.save()
        model.openNote(id)
        e = try show()
        try await settled(e)
        #expect(abs(try place(of: "Line 90", in: e) + 3) < 4)
        #expect((e.view.text as NSString).substring(from: e.view.selectedRange.location).hasPrefix("Line 95"))
        #expect(!e.view.isFirstResponder)
    }

    @Test func aPlaceLeftInACellComesBackBesideTheTable() async throws {
        let id = try #require(library.addNote("Trip", body: "above\n| a | b |\n|---|---|\n| c | d |\nbelow"))
        model.openNote(id)
        var e = try show()
        e.page.focus(e.view)
        e.tables.open(.init(1, 1), at: 6, .end)
        try await Task.sleep(for: .milliseconds(100))
        #expect(e.tables.isOpen)
        model.closeNote()
        model.openNote(id)
        e = try show()
        try await settled(e)
        #expect(e.view.selectedRange == NSRange(location: 5, length: 0) && !e.tables.isOpen && !e.view.isWriting)
    }

    @Test func aNoteOpenedByALinkIsWhereItWasLeftToo() async throws {
        let to = try #require(library.addNote("Plan", body: "one\ntwo")), from = try #require(library.addNote("Trip", body: "see"))
        model.openNote(to)
        var e = try show()
        try await settled(e)
        e.view.selectedRange = NSRange(location: 5, length: 0)
        model.closeNote()
        model.openNote(from)
        _ = try show()
        model.openLinked(to)
        e = try show()
        try await settled(e)
        #expect(e.id == to && e.view.selectedRange == NSRange(location: 5, length: 0) && !e.view.isWriting)
        model.leaveNote()
        #expect(model.note?.id == from)
    }

    @Test func notesTakeTagsLikeToDosAndTheListFiltersByThem() throws {
        let a = try #require(library.addNote("Venue")), b = try #require(library.addNote("Bread"))
        let undo = UndoManager()
        model.undo = undo
        model.go(to: .notes)
        let request = EditorRequest(kind: .tags, todos: [a])
        model.choose(tag: "work", on: true, for: request)
        #expect(library.snapshot.note(a)?.tags == ["work"] && model.values(of: request).map(\.tags) == [["work"]])
        model.noteTag = "work"
        #expect(model.noteSections(in: .notes).flatMap(\.notes).map(\.id) == [a])
        model.newNote()
        #expect(model.note.flatMap { library.snapshot.note($0.id) }?.tags == ["work"])
        model.reveal(note: b)
        #expect(model.noteTag == nil)
        model.choose(tag: "Work", on: false, for: request)
        #expect(library.snapshot.note(a)?.tags == [])
    }

    @Test func spotlightReadsWordsNotMarkdown() {
        let image = AttachmentLink.markdown(UUID(), alt: "The hall")
        library.addNote("Venue", body: "# Plan\n\n\(image)\n\n- [ ] Ask **Céline**\n")
        let s = library.snapshot, n = s.notes[0], set = NoteEntity(n, in: s, plain: n.plainBody(limit: 20_000)).attributeSet
        #expect(set.textContent == "Plan\nThe hall\nAsk Céline")
        #expect(set.contentDescription == "Plan The hall Ask Céline")
    }

    @Test func aNoteBecomesAPDFAndText() async throws {
        let id = try #require(library.addNote("Costs", body: "| Venue | Price |\n|---|---|\n| Boat house | £40 |\n\n- [x] Paid\n\n<script>x</script>\n\n" + String(repeating: "A line about the tides.\n\n", count: 80)))
        let folder = try NoteFile.newFolder(), note = try #require(library.snapshot.note(id))
        defer { try? FileManager.default.removeItem(at: folder) }
        let pdf = try #require(PDFDocument(url: try await NoteFileMaker.make(.pdf, of: note, files: nil, in: folder).url))
        #expect(pdf.pageCount > 1)
        #expect(pdf.string?.contains("Boat house") == true && pdf.string?.contains("|---") == false)
        if let out = ProcessInfo.processInfo.environment["BUREAU_LOOK"] {
            let page = try #require(pdf.page(at: 0))
            try page.thumbnail(of: CGSize(width: 1000, height: 1300), for: .mediaBox).pngData()?.write(to: URL(filePath: out).appending(path: "ios-export.png"))
        }
        #expect(try await NoteFileMaker.text(of: note, files: nil).text.string.contains("☑ Paid"))
    }

    @Test func nothingIsWrittenOnceThisDeviceWasErased() async throws {
        let folder = try NoteFile.newFolder(), id = try #require(library.addNote("Boat", body: AttachmentLink.markdown(UUID(), alt: "Gone")))
        try FileManager.default.removeItem(at: folder)
        let note = try #require(library.snapshot.note(id))
        await #expect(throws: (any Error).self) { try await NoteFileMaker.make(.markdown, of: note, files: nil, in: folder, zipped: true) }
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    @Test func markdownWithImagesIsOneZip() async throws {
        let folder = try NoteFile.newFolder(), id = try #require(library.addNote("Boat"))
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = try AttachmentStore(library: library, folder: folder.appending(path: "store"), transport: nil)
        let png = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 20)).pngData { $0.fill(CGRect(x: 0, y: 0, width: 40, height: 20)) }
        let body = try await store.addImage(png, to: id, alt: "Red boat").markdown
        let session = try #require(library.noteSession(id))
        session.edit(text: body)
        session.save()
        let made = try await NoteFileMaker.make(.markdown, of: try #require(library.snapshot.note(id)), files: store, in: folder, zipped: true)
        #expect(made.url.lastPathComponent == "Boat.zip" && made.missing == 0)
        #expect(try Data(contentsOf: made.url).prefix(2) == Data("PK".utf8))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "Boat").path))
    }
}
