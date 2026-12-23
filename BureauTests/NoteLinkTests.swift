import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
import UIKit
@testable import Bureau

/// Links between notes on a real text view: `>>`, the sheet, and going from note to note and back.
@Suite(.serialized) @MainActor
struct NoteLinkTests {
    let library: Library
    let model: ScreenModel
    let window: UIWindow

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
    }

    private func open(_ body: String, title: String = "Trip") throws -> NoteEditor {
        model.openNote(try #require(library.addNote(title, body: body)))
        let editor = try #require(model.note), controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        editor.page.frame = controller.view.bounds
        controller.view.addSubview(editor.page)
        controller.view.layoutIfNeeded()
        editor.view.becomeFirstResponder()
        editor.view.selectedRange = NSRange(location: body.utf16.count, length: 0)
        return editor
    }

    private func type(_ s: String, _ e: NoteEditor) { for c in s { e.view.insertText(String(c)) } }

    @Test func choosingANoteAfterTwoArrows() async throws {
        let plan = try #require(library.addNote("Plan", body: "x"))
        // Edited later, which is counted in milliseconds.
        try await Task.sleep(for: .milliseconds(5))
        library.addNote("Plants", body: "x")
        let e = try open("See")
        type(" >>", e)
        #expect(e.linker?.completion?.choices.count == 2)
        type("pla", e)
        #expect(e.linker?.completion?.choices.map(\.title) == ["Plants", "Plan", "New note called “pla”"])
        #expect(e.view.keyCommands?.contains { $0.input == UIKeyCommand.inputDownArrow } == true)
        e.linker?.move(by: 1)
        e.view.insertText("\n")
        #expect(e.view.text == "See " + RecordLink.markdown("Plan", plan) && e.linker?.completion == nil && e.session.text == e.view.text)
        e.undo()
        #expect(e.view.text == "See >>pla", "one step")
        #expect(e.view.keyCommands?.contains { $0.input == UIKeyCommand.inputDownArrow } != true)
    }

    @Test func itStaysOutOfTheWay() throws {
        library.addNote("Plan", body: "x")
        let e = try open("a")
        type(" >>pl", e)
        e.linker?.closeCompletion()
        type("a", e)
        #expect(e.linker?.completion == nil && e.view.text == "a >>pla")
        type("\n>>", e)
        #expect(e.linker?.completion != nil)
        type(" said", e)
        #expect(e.linker?.completion == nil)
        type("\n`cat >>", e)
        #expect(e.linker?.completion == nil)
        e.view.setMarkedText(">>", selectedRange: NSRange(location: 2, length: 0))
        #expect(e.linker?.completion == nil)
    }

    @Test func aNewNoteGoesInTheSamePlace() throws {
        let project = library.addProject("Move", area: nil), e = try open("")
        library.moveNotes([e.id], to: NotePlace(project: project))
        type("See >>Boxes", e)
        e.linker?.take(try #require(e.linker?.completion?.choices.last))
        let made = try #require(library.snapshot.notes.first { $0.title == "Boxes" })
        #expect(made.project == project && e.view.text == "See " + RecordLink.markdown("Boxes", made.id))
    }

    @Test func theSheetAddsChangesAndRemoves() throws {
        let plan = try #require(library.addNote("Plan", body: "x")), e = try open("the plan")
        e.view.selectedRange = NSRange(location: 4, length: 4)
        e.format(.link)
        var draft = try #require(e.linker?.draft)
        #expect(draft.address.isEmpty && draft.name == "plan", "what's copied isn't looked at")
        draft.address = "pl"
        draft.choose(try #require(draft.choices.first))
        e.linker?.finish()
        #expect(e.view.text == "the [plan](\(RecordLink.url(plan)))")
        e.view.selectedRange = NSRange(location: 6, length: 0)
        e.format(.link)
        draft = try #require(e.linker?.draft)
        #expect(draft.address == "Plan" && draft.link != nil)
        draft.address = "example.com"
        e.linker?.finish()
        #expect(e.view.text == "the [plan](https://example.com)")
        e.format(.link)
        e.linker?.finish(removing: true)
        #expect(e.view.text == "the plan" && e.linker?.draft == nil)
        e.undo()
        #expect(e.view.text == "the [plan](https://example.com)")
    }

    /// Selecting a whole line takes its end too.
    @Test func aWholeLineCanBeALink() throws {
        let e = try open("one\nthe plan \ntwo")
        e.view.selectedRange = NSRange(location: 4, length: 10)
        e.format(.link)
        let draft = try #require(e.linker?.draft)
        #expect(draft.name == "the plan")
        draft.address = "example.com"
        e.linker?.finish()
        #expect(e.view.text == "one\n[the plan](https://example.com) \ntwo")
    }

    /// Back goes through the notes that links were followed from, which are as they were left.
    @Test func backReturnsToTheNoteALinkWasIn() throws {
        let b = try #require(library.addNote("B", body: "b")), c = try #require(library.addNote("C", body: "c")), a = try open("a")
        a.view.selectedRange = NSRange(location: 1, length: 0)
        model.follow(.record(b), inNote: true)
        #expect(model.noteID == b && model.noteBackTitle == "Trip" && !a.view.isFirstResponder)
        model.follow(.record(c), inNote: true)
        model.follow(.record(a.id), inNote: true)
        #expect(model.trail.map(\.id) == [a.id, b, c] && model.note !== a)
        model.leaveNote()
        #expect(model.noteID == c)
        model.leaveNote(to: 0)
        #expect(model.note === a && model.trail.isEmpty && a.view.selectedRange.location == 1)
        // It's still in step.
        type("!", a)
        #expect(a.session.text == "a!")
        model.follow(.record(b), inNote: true)
        model.openNote(c)
        #expect(model.trail.isEmpty && model.noteBackTitle != "Trip", "chosen from the list, it's the only one")
        model.leaveNote()
        #expect(model.note == nil)
    }

    /// An iPad's window made narrow puts every note on the stack at once.
    @Test func eachNoteUnderKnowsItsOwnWayBack() throws {
        let b = try #require(library.addNote("B", body: "b")), a = try open("a")
        model.follow(.record(b), inNote: true)
        #expect(model.noteStack.map(\.id) == [a.id, b])
        #expect(model.noteBackTitle(from: 1) == "Trip" && model.noteBackTitle(from: 0) != "Trip")
    }

    /// What arrives just before the words a link is for, while its sheet is open, stays out of it.
    @Test func whatArrivesBeforeTheWordsStaysBeforeTheLink() async throws {
        let e = try open("plan")
        e.view.selectedRange = NSRange(location: 0, length: 4)
        e.format(.link)
        try #require(e.linker?.draft).address = "example.com"
        e.session.save()
        try library.store.acknowledge(Dictionary(uniqueKeysWithValues: library.store.pending().map { ($0.id, .applied(seq: 1)) }))
        var s = try #require(try library.store.record(RecordRef(.note, e.id)))
        s.fields["body"] = .string("Header\nplan")
        s.seq += 10
        try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
        library.reload()
        try await Task.sleep(for: .milliseconds(100))
        #expect(e.view.text == "Header\nplan")
        e.linker?.finish()
        #expect(e.view.text == "Header\n[plan](https://example.com)")
    }

    /// A row tapped while a word is being composed takes all of the word.
    @Test func choosingWhileComposing() throws {
        let plan = try #require(library.addNote("Plan", body: "x")), e = try open("See")
        type(" >>", e)
        let choice = try #require(e.linker?.completion?.choices.first)
        e.view.setMarkedText("pl", selectedRange: NSRange(location: 2, length: 0))
        e.linker?.take(choice)
        #expect(e.view.text == "See " + RecordLink.markdown("Plan", plan) && e.view.markedTextRange == nil)
    }

    /// In a table's cell too, where a pipe in the title is kept from ending it. The sheet takes the keyboard, and gives it back.
    @Test func inACell() async throws {
        let plan = try #require(library.addNote("Plan | B", body: "x")), e = try open("| A | B |\n|---|---|\n| x |  |\n")
        let cell = e.view.cell, link = "[Plan \\| B](\(RecordLink.url(plan)))"
        e.tables.open(.init(1, 1), at: 0, .end)
        for c in "See >>pl" { cell.insertText(String(c)) }
        #expect(e.linker?.completion?.choices.map(\.title) == ["Plan | B", "New note called “pl”"] && e.page.showsChoices)
        #expect(cell.keyCommands?.count { $0.input == UIKeyCommand.inputDownArrow && $0.modifierFlags.isEmpty } == 1)
        cell.insertText("\n")
        #expect(e.view.text == "| A | B |\n|---|---|\n| x | See \(link) |\n" && e.tables.place == .init(1, 1) && !e.page.showsChoices)
        e.undo()
        #expect(e.view.text.hasSuffix("| x | See >>pl |\n"), "one step")
        e.tables.open(.init(1, 0), at: 0, .all)
        e.format(.link)
        let draft = try #require(e.linker?.draft)
        #expect(draft.name == "x")
        draft.address = "example.com/a|b"
        // As the sheet's own field does.
        let field = UITextField(frame: CGRect(x: 0, y: 0, width: 100, height: 40))
        window.rootViewController?.view.addSubview(field)
        field.becomeFirstResponder()
        for _ in 0..<40 where e.tables.isOpen { try await Task.sleep(for: .milliseconds(50)) }
        #expect(!e.tables.isOpen)
        e.linker?.finish()
        #expect(e.view.text.contains("| [x](https://example.com/a%7Cb) | See"))
        e.linker?.sheetClosed()
        for _ in 0..<40 where !cell.isFirstResponder { try await Task.sleep(for: .milliseconds(50)) }
        #expect(e.tables.place == .init(1, 0) && cell.isFirstResponder)
    }

    /// A cell its row doesn't have yet, and words on either side of a line break.
    @Test func inACellThatIsntWrittenYet() throws {
        let e = try open("| A | B | C |\n|---|---|---|\n| x |\n| one<br>two |\n")
        e.tables.open(.init(1, 2), at: 0, .end)
        e.format(.link)
        try #require(e.linker?.draft).address = "example.com"
        e.linker?.finish()
        #expect(e.tables.grid?.table.text(1, 2) == "https://example.com" && e.tables.grid?.table.text(1, 0) == "x")
        e.linker?.sheetClosed()
        e.tables.open(.init(2, 0), at: 0, .all)
        e.format(.link)
        #expect(e.linker?.draft == nil)
        e.tables.open(.init(2, 0), at: 0, .at(NSRange(location: 4, length: 3)))
        e.format(.link)
        try #require(e.linker?.draft).address = "example.com"
        e.linker?.finish()
        #expect(e.view.text.hasSuffix("| one<br>[two](https://example.com) |\n"))
        // Words put before them on another device meanwhile don't have it split them.
        e.linker?.sheetClosed()
        e.tables.open(.init(1, 0), at: 0, .all)
        e.format(.link)
        let draft = try #require(e.linker?.draft)
        draft.address = "example.com"
        e.session.edit(text: e.session.text.replacing("| x |", with: "| say x |"))
        e.pull()
        e.linker?.finish()
        #expect(e.tables.grid?.table.text(1, 0) == "say [x](https://example.com)")
    }

    @Test func anAddressCanAlsoBeATitle() throws {
        let readme = try #require(library.addNote("README.md", body: "x")), e = try open("- item")
        e.view.selectedRange = NSRange(location: 0, length: 6)
        e.format(.link)
        let draft = try #require(e.linker?.draft)
        #expect(draft.name == "item" && draft.highlighted == nil)
        draft.address = "README.md"
        #expect(draft.url == "https://README.md" && draft.highlighted == nil && draft.choices.map(\.id) == [.record(readme)])
        draft.choose(draft.choices[0])
        #expect(draft.choices.isEmpty)
        e.linker?.finish()
        #expect(e.view.text == "- [item](\(RecordLink.url(readme)))")
        // The address on its own can't stop being one.
        e.apply(TextEdit(NSRange(location: 0, length: e.view.text.utf16.count), "https://a.com"), name: "x")
        e.view.selectedRange = NSRange(location: 3, length: 0)
        e.format(.link)
        #expect(e.linker?.draft?.canRemove == false)
    }

    @Test func aLinkToNothingSaysSo() throws {
        let e = try open("a")
        model.follow(.record(UUID()), inNote: true)
        #expect(model.missingLink != nil && model.note === e)
        model.missingLink = nil
        let b = try #require(library.addNote("B", body: "b"))
        library.deleteNotes([b])
        model.follow(.record(b))
        #expect(model.missingLink?.contains("Trash") == true && model.note === e)
    }

    @Test func historyShowsLinksAsWordsToFollow() throws {
        let id = UUID(), url = RecordLink.url(id)
        var line = AttributedString("- See [Plan](\(url)) and [w](https://a.com), [x](javascript:x)")
        line.followLinks(changed: [], url: NoteEditor.url)
        #expect(String(line.characters) == "- See Plan and [w](https://a.com), [x](javascript:x)")
        #expect(line.runs.compactMap(\.link).map(\.absoluteString) == [url, "https://a.com"])
        // Only where it goes has changed.
        let text = "[Plan](\(url))"
        line = AttributedString(text)
        line.followLinks(changed: [NSRange(location: 25, length: 36)], url: NoteEditor.url)
        #expect(String(line.characters) == text)
    }
}
