import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import Bureau

/// Images in the note editor: where they go, that typing around one doesn't break it, and that only what's in sight is held.
@Suite(.serialized) @MainActor
struct NoteImageTests {
    let library: Library
    let model: ScreenModel
    let files: AttachmentStore
    let window: UIWindow

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        files = try AttachmentStore(library: library, folder: FileManager.default.temporaryDirectory.appending(path: "ImageTests-" + UUID().uuidString), transport: nil)
        window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
    }

    private func open(_ body: String, title: String = "Trip") throws -> NoteEditor {
        model.openNote(try #require(library.addNote(title, body: body)))
        let editor = try #require(model.note), controller = UIViewController()
        editor.files = files
        window.rootViewController = controller
        window.makeKeyAndVisible()
        editor.page.frame = controller.view.bounds
        controller.view.addSubview(editor.page)
        controller.view.layoutIfNeeded()
        return editor
    }

    private func photo(_ e: NoteEditor, _ alt: String = "Hills") async throws -> String {
        try await files.addImage(try #require(SamplePictures.picture(width: 1200, height: 800)), to: e.id, alt: alt).markdown
    }

    /// A file as the picker leaves one.
    private func jpeg() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".jpg")
        try #require(SamplePictures.picture(width: 1200, height: 800)).write(to: url)
        return url
    }

    /// As from the keyboard, which asks the delegate first.
    private func type(_ e: NoteEditor, _ words: String) {
        if e.textView(e.view, shouldChangeTextIn: e.view.selectedRange, replacementText: words) { e.view.insertText(words) }
    }

    @Test func anImageGetsALineOfItsOwn() {
        let m = "![](x)"
        func put(_ text: String, _ at: Int) -> (String, Int) {
            let e = NoteEditor.insertion(of: m, into: text, at: at)
            return ((text as NSString).replacingCharacters(in: e.range, with: e.text), e.selection!.location)
        }
        #expect(put("", 0) == ("![](x)\n", 7))
        #expect(put("one", 1) == ("one\n\n![](x)\n", 12))
        #expect(put("one\ntwo", 1) == ("one\n\n![](x)\ntwo", 12))
        #expect(put("one\n\ntwo", 4) == ("one\n![](x)\ntwo", 11))
    }

    @Test func picturesTakeTheirRoomAtOnceAndGoInWhereTheCursorWasThen() async throws {
        let e = try open("one\ntwo\n")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.add([.file(try jpeg()), .file(try jpeg())], at: e.spot(3))
        // Goes on typing on another line meanwhile.
        e.view.selectedRange = NSRange(location: 8, length: 0)
        type(e, "three")
        for _ in 0..<100 where e.adding > 0 { try await Task.sleep(for: .milliseconds(50)) }
        let ids = AttachmentLink.ids(in: e.view.text)
        #expect(ids.count == 2)
        #expect(e.view.text == "one\n\n![](\(AttachmentLink.url(ids[0])))\n![](\(AttachmentLink.url(ids[1])))\ntwo\nthree")
        #expect(e.view.selectedRange.location == e.view.text.utf16.count, "the cursor stays where I'm typing")
        e.view.layoutIfNeeded()
        let shown = try #require(e.view.picture(ids[0], near: 0))
        #expect(abs(shown.frame.width / shown.frame.height - 1.5) < 0.02 && shown.frame.width > 200)
        e.view.undoManager?.undo()
        #expect(AttachmentLink.ids(in: e.view.text).count < 2)
    }

    @Test func aNewNoteLeftBeforeItsImageIsReadyKeepsIt() async throws {
        model.newNote()
        weak let e = model.note
        let id = try #require(e?.id), url = try jpeg()
        e?.files = files
        e?.add([.file(url)], at: NoteSpot(0))
        model.closeNote()
        #expect(library.snapshot.note(id) != nil)
        for _ in 0..<100 where e != nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(e == nil, "the editor is still in memory")
        #expect(library.snapshot.note(id).map { AttachmentLink.ids(in: $0.body).count } == 1)
        #expect(!FileManager.default.fileExists(atPath: url.path), "the picker's copy is still there")
    }

    @Test func anImageWaitsForAWordBeingComposedAndIsntPutInADeletedNote() async throws {
        let e = try open("words\n")
        e.view.becomeFirstResponder()
        e.view.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        e.add([.file(try jpeg())], at: NoteSpot(0))
        try await Task.sleep(for: .seconds(1))
        #expect(e.view.markedTextRange != nil && !e.view.text.contains("bureau:"))
        e.view.unmarkText()
        for _ in 0..<60 where e.adding > 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(e.view.text.contains("にほん") && AttachmentLink.ids(in: e.session.text).count == 1)

        // Nor one in the title.
        let titled = try open("words\n")
        titled.view.title.becomeFirstResponder()
        titled.view.title.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0))
        titled.add([.file(try jpeg())], at: NoteSpot(0))
        try await Task.sleep(for: .seconds(1))
        #expect(titled.view.title.markedTextRange != nil && !titled.view.text.contains("bureau:"))
        titled.view.title.unmarkText()
        for _ in 0..<60 where titled.adding > 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(AttachmentLink.ids(in: titled.session.text).count == 1)

        let gone = try open("words\n")
        gone.add([.file(try jpeg())], at: NoteSpot(0))
        library.deleteNotes([gone.id])
        for _ in 0..<60 where gone.adding > 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(gone.adding == 0 && gone.view.text == "words\n" && gone.session.text == "words\n")
    }

    @Test func anImageThatComesLateIsShown() async throws {
        let e = try open("words\n"), id = UUID.v7()
        e.session.edit(text: AttachmentLink.markdown(id) + "\nwords\n")
        e.pull()
        e.view.layoutIfNeeded()
        let unknown = try #require(e.view.picture(id, near: 0)).frame.size
        let made = try await files.addImage(try #require(SamplePictures.picture(width: 1200, height: 800)), to: e.id).attachment
        var record = try #require(try library.store.record(RecordRef(.attachment, made.id)))
        record.ref = RecordRef(.attachment, id)
        record.seq = 9
        try library.store.apply(PullResponse(records: [record], cursor: 9, more: false))
        e.syncChanged()
        e.view.layoutIfNeeded()
        let picture = try #require(e.view.picture(id, near: 0))
        #expect(picture.frame.height > unknown.height)
        for _ in 0..<60 where picture.image == nil { try await Task.sleep(for: .milliseconds(50)) }
        #expect(picture.image != nil)
    }

    @Test func describingAnImageKeepsTheSelectionInTheText() {
        let edit = TextEdit(NSRange(location: 2, length: 10), "abc")
        #expect(NoteEditor.moved(NSRange(location: 14, length: 3), by: edit) == NSRange(location: 7, length: 3))
        let end = NSMaxRange(NoteEditor.moved(NSRange(location: 5, length: 7), by: edit))
        #expect(end <= 5)
    }

    @Test func aFileInATableStaysInItsCell() throws {
        let e = try open("| Item | File |\n|---|---|\n| Venue | [Costs.pdf](bureau://attachment/\(UUID.v7().uuidString.lowercased())) |\n\nwords\n")
        var found = false
        e.view.textStorage.enumerateAttribute(.noteFile, in: NSRange(location: 0, length: e.view.textStorage.length)) { v, _, _ in if v != nil { found = true } }
        #expect(!found)
    }

    @Test func aCopyGoesWithWhatHeldIt() async throws {
        let e = try open("words\n"), image = try await photo(e), id = try #require(AttachmentLink.ids(in: image).first)
        var controller: UIViewController? = UIViewController(), copy: NoteFile.Copy? = try await NoteFile.copy(id, named: "Hills", files: files)
        let url = try #require(copy?.url)
        copy?.keep(with: try #require(controller))
        copy = nil
        #expect(controller != nil && FileManager.default.fileExists(atPath: url.path))
        controller = nil
        #expect(!FileManager.default.fileExists(atPath: url.path))
        #expect(try await NoteFile.copy(id, named: "../a\u{202E}b.command", files: files).url.lastPathComponent.hasPrefix("ab.command."), "what it is says how it opens")
    }

    @Test func typingAndBackspaceBesideAnImageLeaveItWhole() async throws {
        let e = try open("words\n"), image = try await photo(e)
        e.session.edit(text: "\(image)\nwords\n")
        e.pull()
        e.view.becomeFirstResponder()
        let end = image.utf16.count
        e.view.selectedRange = NSRange(location: end, length: 0)
        type(e, "a")
        #expect(e.view.text == "\(image)\na\nwords\n")
        e.view.selectedRange = NSRange(location: 0, length: 0)
        type(e, "b")
        #expect(e.view.text == "b\n\(image)\na\nwords\n")
        // Each a step of its own to undo, as from a keyboard.
        try await Task.sleep(for: .milliseconds(50))
        // At the start of the words under it, Backspace goes to it, and only then takes it away.
        e.view.selectedRange = NSRange(location: 2 + end + 1, length: 0)
        e.view.deleteBackward()
        #expect(e.view.text == "b\n\(image)\na\nwords\n" && e.view.selectedRange.location == 2 + end)
        e.view.deleteBackward()
        #expect(e.view.text == "b\n\na\nwords\n")
        try await Task.sleep(for: .milliseconds(50))
        e.view.undoManager?.undo()
        #expect(e.view.text == "b\n\(image)\na\nwords\n")
    }

    @Test func aPastedImageBecomesThisNotesOwn() async throws {
        let first = try open("one\n", title: "First"), image = try await photo(first)
        let e = try open("two\n", title: "Second")
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: 4, length: 0)
        type(e, "See\n\(image)\n")
        let id = try #require(AttachmentLink.ids(in: e.view.text).first)
        #expect(e.view.text.hasPrefix("two\nSee\n![Hills](") && !image.contains(id.uuidString.lowercased()))
        #expect(files.attachment(id)?.owner == RecordRef(.note, e.id))
    }

    /// Its Markdown wraps under it on the cursor's line, with the cursor beside its last letter, and hides elsewhere.
    @Test func theMarkdownShowsOnlyOnTheCursorsLine() async throws {
        let e = try open("words\n"), image = try await photo(e, "Hills at dusk, seen from the terrace of the venue on the first evening")
        e.session.edit(text: "\(image)\nwords\n")
        e.pull()
        e.view.layoutIfNeeded()
        let id = try #require(AttachmentLink.ids(in: image).first), picture = try #require(e.view.picture(id, near: 0))
        func font() -> CGFloat { (e.view.textStorage.attribute(.font, at: 1, effectiveRange: nil) as? UIFont)?.pointSize ?? 0 }
        #expect(font() < 1)
        e.view.becomeFirstResponder()
        e.view.selectedRange = NSRange(location: image.utf16.count, length: 0)
        e.view.layoutIfNeeded()
        #expect(font() > 8)
        let caret = e.view.caretRect(for: try #require(e.view.selectedTextRange?.end))
        #expect(caret.minY > picture.frame.maxY - 1 && caret.height < 40 && caret.maxX < e.view.bounds.width)
        e.view.selectedRange = NSRange(location: image.utf16.count + 3, length: 0)
        #expect(font() < 1)
    }

    @Test func onlyThePicturesInSightAreHeld() async throws {
        let e = try open("words\n")
        var text = ""
        for i in 0..<12 { text += try await photo(e, "\(i)") + "\n\nSome words.\n\n" }
        e.session.edit(text: text)
        e.pull()
        for y in stride(from: 0.0, through: 3000, by: 250) {
            e.view.contentOffset.y = y
            e.view.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(60))
        }
        let views = e.view.subviews.compactMap { $0 as? NotePictureView }
        #expect(views.count < 12 && views.count { $0.image != nil } <= 6, "\(views.count) views")
    }

    @Test func whatsPastedIsAFileOrWords() {
        func item(_ types: [UTType], name: String? = nil) -> NSItemProvider {
            let p = NSItemProvider()
            for t in types { p.registerDataRepresentation(forTypeIdentifier: t.identifier, visibility: .all) { $0(Data(), nil); return nil } }
            p.suggestedName = name
            return p
        }
        #expect(NoteAddition.type(of: item([.png])) == .png && NoteAddition.type(of: item([.url, .jpeg])) == .jpeg)
        #expect(NoteAddition.type(of: item([.pdf], name: "Plan")) == .pdf)
        #expect(NoteAddition.type(of: item([.utf8PlainText])) == nil && NoteAddition.type(of: item([.url])) == nil && NoteAddition.type(of: item([.rtf, .utf8PlainText])) == nil)
    }
}
