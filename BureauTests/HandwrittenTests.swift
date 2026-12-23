import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Testing
import UIKit
@testable import Bureau

/// A note written by hand: where its page and its text go, what each choice shows, and a page that comes again.
@Suite(.serialized) @MainActor
struct HandwrittenTests {
    let library: Library
    let model: ScreenModel
    let files: AttachmentStore
    let window: UIWindow

    init() throws {
        UserDefaults.standard.removeObject(forKey: PageMode.key)
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        files = try AttachmentStore(library: library, folder: FileManager.default.temporaryDirectory.appending(path: "HandwrittenTests-" + UUID().uuidString), transport: nil)
        window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        SampleHandwriting.fill(library, files)
    }

    private func note(_ title: String) throws -> Note { try #require(library.snapshot.notes(in: .handwritten).first { $0.title == title }) }

    private func open(_ title: String = "Offsite — sync and agents", width: CGFloat = 402) throws -> NoteEditor {
        let n = try note(title)
        model.openNote(n.id)
        let editor = try #require(model.note), controller = UIViewController()
        editor.files = files
        window.rootViewController = controller
        window.makeKeyAndVisible()
        editor.page.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        controller.view.addSubview(editor.page)
        show(n, in: editor)
        return editor
    }

    /// As the screen does each time the library changes.
    private func show(_ n: Note, in e: NoteEditor) {
        e.setPaper(n.page.map { NoteImage(id: $0, alt: n.scan?.pageName ?? "") }, isUnread: n.isUnread)
        e.page.setNeedsLayout()
        e.page.layoutIfNeeded()
        e.view.layoutIfNeeded()
    }

    private func wait(_ until: () -> Bool) async throws {
        for _ in 0..<100 where !until() { try await Task.sleep(for: .milliseconds(30)) }
    }

    @Test func thePageIsBesideTheTextOnlyWithRoomForBoth() {
        func plan(_ w: CGFloat, _ h: CGFloat, body: CGFloat = 17, _ shows: PageMode = .both) -> PaperPlan { PaperPlan(in: CGSize(width: w, height: h), bodySize: body, ratio: NotePaper.usual, shows: shows) }
        #expect(!plan(402, 874).isBeside && !plan(500, 1000).isBeside)
        #expect(plan(740, 1000).isBeside && plan(1100, 800).isBeside)
        #expect(!plan(740, 1000, body: 53).isBeside, "the largest text needs the whole width")
        // Every size a window can have: inside its margins, and the text never too narrow to read.
        for w in stride(from: CGFloat(320), through: 1400, by: 27) {
            for h in stride(from: CGFloat(320), through: 1400, by: 90) {
                for body in [CGFloat(17), 28, 53] {
                    for shows in PageMode.allCases {
                        let p = plan(w, h, body: body, shows)
                        #expect(p.side >= 20 && p.side + p.column <= w - 19.5 && p.textWidth >= min(w - 80, 280) - 1, "\(w)x\(h) \(body) \(shows)")
                        #expect((p.page == nil) == (shows == .text) && (p.page?.width ?? 0) <= p.column + 0.5)
                    }
                }
            }
        }
        // Whole when it's alone.
        let alone = plan(402, 874, .page).page!
        #expect(abs(alone.height / alone.width - NotePaper.usual) < 0.01)
    }

    @Test func theToDosOnAPageAreSaidInASentence() {
        func words(_ same: Int, _ new: Int, _ mine: Int = 0) -> String {
            let (said, add) = PageTodosBox.words(same + new + mine, same: same, new: new)
            return said + (add.map { " \($0)." } ?? "")
        }
        #expect(words(1, 1) == "2 to-dos on this page. 1 is the same as one you already have; add the other.")
        #expect(words(0, 1) == "1 to-do on this page. Add it.")
        #expect(words(0, 3) == "3 to-dos on this page. Add all 3.")
        #expect(words(1, 0) == "1 to-do on this page. You already have it.")
        #expect(words(1, 2, 1) == "4 to-dos on this page. 1 is the same as one you already have, 1 is in your lists; add the other 2.")
        #expect(words(0, 0, 2) == "2 to-dos on this page. They’re in your lists.")
    }

    @Test func eachChoiceShowsWhatItSaysAndIsKept() throws {
        let e = try open()
        #expect(e.shows == .both && e.view.sheet?.isHidden == false && e.view.isEditable)
        let top = e.view.caretRect(for: e.view.beginningOfDocument).minY
        #expect(top > e.view.sheet!.frame.maxY)
        e.show(.page)
        #expect(!e.view.isEditable && e.view.hidesText && e.view.contentSize.height < 2000, "nothing scrolls down to the text")
        #expect(e.view.caretRect(for: e.view.beginningOfDocument).minY > 50_000)
        e.show(.text)
        #expect(e.view.sheet?.isHidden != false && e.view.isEditable)
        #expect(e.view.caretRect(for: e.view.beginningOfDocument).minY < top)
        #expect(PageMode.saved == .text)
        // An ordinary note has none of this.
        library.addNote("Plain", body: "x")
        e.setPaper(nil, isUnread: false)
        e.show(.page)
        #expect(!e.view.hidesText && e.view.isEditable)
    }

    @Test func aSearchShowsTheWordsButDoesntChooseForMe() throws {
        PageMode.save(.page)
        let e = try open()
        #expect(e.view.hidesText)
        e.find(SearchWords("API"))
        #expect(e.shows == .both && e.view.isEditable && PageMode.saved == .page)
    }

    @Test func writingBringsTheTextBack() throws {
        PageMode.save(.page)
        let e = try open()
        // Return in the title goes on to the text.
        _ = e.textView(e.view.title, shouldChangeTextIn: NSRange(location: 0, length: 0), replacementText: "\n")
        #expect(e.shows == .both && e.view.isEditable && PageMode.saved == .page)
        e.show(.page)
        e.format(.tickAll(true))
        #expect(e.shows == .both, "nothing changes out of sight")
    }

    @Test func aPageThatComesAgainTakesTheOldOnesPlaceOnceItsHere() async throws {
        let e = try open(), n = try note("Offsite — sync and agents")
        let sheet = try #require(e.view.sheet)
        try await wait { sheet.image != nil }
        let old = try #require(sheet.image)
        e.view.selectedRange = NSRange(location: 5, length: 0)
        // Written on again, and this device can't have the new image yet.
        SampleHandwriting.bring(SampleHandwriting.pages[2], as: n.id, to: library, files, isAway: true)
        let away = try #require(library.snapshot.note(n.id))
        #expect(away.page != n.page)
        show(away, in: e)
        try await wait { sheet.isLate }
        #expect(sheet.isLate && sheet.image === old, "the old one stays, and the next sync tries again")
        // And now it can.
        SampleHandwriting.bring(SampleHandwriting.pages[2], as: n.id, to: library, files)
        show(try #require(library.snapshot.note(n.id)), in: e)
        try await wait { sheet.trouble == nil && sheet.image != nil && sheet.image !== old }
        #expect(!sheet.isLate && sheet.image !== old && e.view.sheet === sheet)
    }

    @Test func thePageIsOnDarkPaperOnlyInTheDark() async throws {
        let e = try open(), sheet = try #require(e.view.sheet), id = try #require(sheet.picture?.id)
        func corner(_ image: CGImage) throws -> [UInt8] {
            var p = [UInt8](repeating: 0, count: 4)
            let c = try #require(CGContext(data: &p, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            c.draw(try #require(image.cropping(to: CGRect(x: 2, y: 2, width: 4, height: 4))), in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return p
        }
        window.overrideUserInterfaceStyle = .light
        try await wait { sheet.image != nil }
        let light = try #require(sheet.image?.cgImage)
        #expect(try corner(light)[0] > 0xF0)
        window.overrideUserInterfaceStyle = .dark
        try await wait { sheet.image?.cgImage !== light }
        #expect(try corner(try #require(sheet.image?.cgImage))[0] < 0x40)
        // A copy or a file is the page as it is.
        let kept = try #require(UIImage(data: try await files.data(for: id))?.cgImage)
        #expect(try corner(kept)[0] == 0xFF)
    }

    @Test func undoShowsTheTextItChanges() throws {
        let e = try open(), was = e.session.text
        e.view.selectedRange = NSRange(location: 0, length: 0)
        if e.textView(e.view, shouldChangeTextIn: e.view.selectedRange, replacementText: "x") { e.view.insertText("x") }
        let written = e.session.text
        #expect(written != was)
        e.show(.page)
        // Nothing is typed in, and ⌘Z, a shake and three fingers still find it.
        #expect(e.page.isFirstResponder)
        let undo = try #require(e.page.undoManager)
        #expect(undo.canUndo)
        undo.undo()
        #expect(e.session.text == was && e.shows == .both && e.view.isEditable && PageMode.saved == .page)
        e.show(.page)
        try #require(e.page.undoManager).redo()
        #expect(e.session.text == written && e.shows == .both)
        // What was done last goes first: here, adding what's on the page.
        e.show(.page)
        let window = try #require(window.undoManager), t = try #require(library.snapshot.pageTodos(of: try note("Offsite — sync and agents")).first { $0.isSuggested })
        model.undo = window
        library.accept(t.id, undo: window)
        try #require(e.page.undoManager).undo()
        #expect(library.snapshot.todo(t.id)?.state == .suggested && e.session.text == written && e.view.hidesText)
    }

    /// As Nightly sends it, once it has read the page.
    private func transcribe(_ n: Note, _ body: String) {
        var page = SampleHandwriting.pages[1]
        (page.body, page.reader) = (body, "Nightly")
        SampleHandwriting.bring(page, as: n.id, to: library, files)
    }

    @Test(arguments: PageMode.allCases) func aTranscriptThatArrivesWhileThePageIsOpen(_ mode: PageMode) async throws {
        PageMode.save(mode)
        let e = try open("Offsite, page 3"), n = try note("Offsite, page 3")
        #expect(!e.view.placeholder.isHidden)
        transcribe(n, "Who does what\n")
        show(try #require(library.snapshot.note(n.id)), in: e)
        try await wait { e.view.text == "Who does what\n" }
        #expect(e.view.text == "Who does what\n" && e.session.text == "Who does what\n")
        #expect(e.view.placeholder.isHidden, "nothing is drawn over it")
        // And it's what the next change is made to.
        e.show(.both)
        e.view.selectedRange = NSRange(location: 3, length: 0)
        if e.textView(e.view, shouldChangeTextIn: e.view.selectedRange, replacementText: "!") { e.view.insertText("!") }
        #expect(e.session.text == "Who! does what\n")
    }

    @Test func aNoteKnowsItsPageBeforeItsOnScreen() throws {
        PageMode.save(.page)
        let n = try note("Offsite — sync and agents")
        library.leave(n.id, at: ReadingPlace(top: TextSpot(at: 40, in: n.body), offset: 0, cursor: TextSpot(at: 40, in: n.body)))
        model.openNote(n.id)
        let e = try #require(model.note)
        #expect(e.isHandwritten && e.view.hidesText && e.arrival == nil, "it opens at the top of the page")
        model.closeNote()
        model.openNote(n.id, finding: SearchWords("API"))
        #expect(model.note?.shows == .both && model.note?.view.hidesText == false)
    }

    @Test func anOldSearchDoesntLightThePageLater() throws {
        PageMode.save(.text)
        let e = try open()
        e.find(SearchWords("API"))
        e.view.layoutIfNeeded()
        #expect(!e.view.lightsSheet)
    }

    @Test func aToDoTurnedDownLeavesTheNote() throws {
        let n = try note("Offsite — sync and agents"), new = library.snapshot.pageTodos(of: n).first { $0.isSuggested }, t = try #require(new)
        #expect(PageTodosBox.others(n, in: library.snapshot).isEmpty)
        library.dismiss(t, from: n)
        #expect(PageTodosBox.others(n, in: library.snapshot).isEmpty)
    }

    @Test func voiceOverReadsThePageBetweenItsNameAndItsText() throws {
        let e = try open()
        let elements = try #require(e.page.accessibilityElements as? [NSObject])
        let title = try #require(elements.firstIndex { $0 === e.view.title }), sheet = try #require(elements.firstIndex { $0 === e.view.sheet }), text = try #require(elements.firstIndex { $0 === e.view })
        #expect(title < sheet && sheet < text)
        #expect(e.view.sheet?.accessibilityLabel == "Handwritten page, Page 2 of Offsite")
        e.show(.page)
        #expect(!(e.page.accessibilityElements as? [NSObject] ?? []).contains { $0 === e.view })
    }

    @Test func addingFromAPageIsOneStepToUndo() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let n = try note("Offsite — sync and agents")
        #expect(library.snapshot.pageTodos(of: n).count(where: \.isSuggested) == 1)
        undo.beginUndoGrouping()
        library.acceptAll(library.snapshot.pageTodos(of: n), undo: undo)
        undo.endUndoGrouping()
        #expect(library.snapshot.pageTodos(of: n).count(where: \.isSuggested) == 0)
        undo.undo()
        #expect(library.snapshot.pageTodos(of: n).count(where: \.isSuggested) == 1)
    }

    @Test func spotlightSaysWhichPageItIs() throws {
        func entity(_ title: String) throws -> NoteEntity { let n = try note(title); return NoteEntity(n, in: library.snapshot, plain: n.plainBody(limit: 20_000)) }
        let read = try entity("Offsite — sync and agents").attributeSet, unread = try entity("Offsite, page 3").attributeSet
        #expect(read.keywords?.contains("handwritten") == true && read.keywords?.contains("Offsite") == true)
        #expect(read.contentDescription?.hasPrefix("Sync has to work") == true)
        #expect(unread.contentDescription == "reMarkable, page 3 of Offsite. Not transcribed yet.")
    }
}
