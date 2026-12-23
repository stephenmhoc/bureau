import AppKit
import BureauCore
import BureauEngine
import BureauKit
import BureauPublish
import SwiftUI
import Testing
@testable import BureauMac

/// Images in the real page: where they land, how much room they take, and that nothing around them is lost. Uses
/// pasteboards of its own, never the Mac's.
@MainActor
struct NoteImagesTests {
    let library = Library(store: try! ReplicaStore(actor: .user(device: "mac"), node: "mac"))

    private func inWindow(_ body: (WindowModel, NSWindow) async throws -> Void) async throws {
        let app = AppModel(library: library)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: MainWindow().environment(library).environment(app))
        window.orderBack(nil)
        defer { window.close() }
        try await settle(400)
        try await body(try #require(app.windows.allObjects.first), window)
    }

    private func settle(_ ms: Int = 60) async throws { try await Task.sleep(for: .milliseconds(ms)) }

    /// An edit to review and a conflict at once: named when there's room, counted together when there isn't.
    @Test func whatsToReviewFitsANarrowPage() async throws {
        SampleData.fill(library)
        let note = try #require(library.snapshot.notes(in: .notes).first { $0.unreviewed > 0 && $0.conflicts > 0 })
        #expect(HistoryWords.toReview(library.toReview(note)) == "1 edit to review, changed in two places")
        #expect(HistoryWords.toReview(library.toReview(note), short: true) == "2 to review")
        #expect(HistoryWords.toReview((0, 1)) == "Changed in two places" && HistoryWords.toReview((0, 0), short: true) == nil)
    }

    private func until(_ done: () -> Bool) async throws { for _ in 0..<100 where !done() { try await settle(30) } }

    private func editor(_ body: String, _ model: WindowModel, title: String = "Trip") throws -> NoteEditor {
        let id = try #require(library.addNote(title, body: body))
        model.revealNote(id)
        return try #require(model.noteEditor)
    }

    private func png(_ width: Int = 400, _ height: Int = 200) -> Data {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        return rep.representation(using: .png, properties: [:])!
    }

    private func pasteboard(_ fill: (NSPasteboard) -> Void) -> NSPasteboard {
        let p = NSPasteboard(name: .init("test-" + UUID().uuidString))
        p.clearContents()
        fill(p)
        return p
    }

    private func image(_ e: NoteEditor) throws -> (id: UUID, range: NSRange) {
        let id = try #require(AttachmentLink.ids(in: e.text).first)
        return (id, (e.text as NSString).range(of: AttachmentLink.markdown(id)))
    }

    @Test func aPastedImageLandsWhereTheCursorWasWhileWritingGoesOn() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\ntwo\n", model)
            let p = pasteboard { $0.setData(png(), forType: .png) }
            defer { p.releaseGlobally() }
            e.focusText()
            e.page.setSelectedRange(NSRange(location: 3, length: 0))
            #expect(e.page.pasteFiles(from: p))
            // Typed above and at the end before the image is ready.
            e.page.setSelectedRange(NSRange(location: 0, length: 0))
            e.page.insertText("zero ", replacementRange: NSRange(location: NSNotFound, length: 0))
            try await until { e.text.contains(AttachmentLink.prefix) }
            let (id, range) = try image(e)
            #expect(e.text == "zero one\n\(AttachmentLink.markdown(id))\ntwo\n")
            #expect(e.page.selectedRange() == NSRange(location: 5, length: 0))
            // 400 × 200 pixels at two to a point is 200 × 100, or as much as is easy to see.
            let rect = try #require(e.page.marks.imageRect(at: range.location))
            let line = e.page.marks.lineFragmentRect(forGlyphAt: e.page.marks.glyphIndexForCharacter(at: range.location), effectiveRange: nil)
            #expect(abs(rect.width - rect.height * 2) <= 1 && line.height > rect.height && line.height < rect.height + 40)
            e.undo()
            #expect(e.text == "zero one\ntwo\n")
            e.redo()
            e.flush()
            #expect(library.snapshot.note(e.id)?.body == e.text)
        }
    }

    @Test func typingOverTheSelectionAnImageWasToReplaceKeepsWhatWasTyped() async throws {
        try await inWindow { model, _ in
            let e = try editor("one two three", model)
            e.focusText()
            e.page.setSelectedRange(NSRange(location: 4, length: 3))
            e.add([.image(png())], at: e.page.selectedRange())
            for c in "xyz" { e.page.insertText(String(c), replacementRange: NSRange(location: NSNotFound, length: 0)) }
            try await until { e.text.contains(AttachmentLink.prefix) }
            #expect(e.text.contains("xyz three") && e.text.hasPrefix("one "))
        }
    }

    @Test func aNewNoteLeftBeforeItsImageIsReadyIsKept() async throws {
        try await inWindow { model, _ in
            model.go(to: .notes)
            model.newNote()
            let e = try #require(model.noteEditor)
            e.add([.image(png())], at: NSRange())
            model.go(to: .today)
            try await until { library.snapshot.note(e.id)?.body.contains(AttachmentLink.prefix) == true }
            #expect(library.snapshot.note(e.id)?.body.contains(AttachmentLink.prefix) == true)
        }
    }

    @Test func aPageOfManyImagesLoadsThemAllAndSettles() async throws {
        try await inWindow { model, _ in
            let e = try editor("", model), store = try #require(e.files.store)
            var body = ""
            for _ in 0..<20 { body += try await store.addImage(png(40, 6), to: e.id).markdown + "\n" }
            e.insert(text: body, at: NSRange())
            try await settle(800)
            let shown = e.page.shownFileIDs()
            #expect(shown.count > 10)
            for id in shown { if case .ready = e.files.picture(id, size: CGSize(width: 40, height: 6), scale: 1) {} else { Issue.record("not loaded") } }
        }
    }

    @Test func aFileIsAChipInTheTextAndTextBeatsAPictureOfIt() async throws {
        try await inWindow { model, _ in
            let e = try editor("See .", model)
            let url = FileManager.default.temporaryDirectory.appending(path: "Agenda [1].pdf")
            try Data("x".utf8).write(to: url)
            e.add([.file(url)], at: NSRange(location: 4, length: 0))
            try await until { e.text.contains(AttachmentLink.prefix) }
            let id = try #require(AttachmentLink.ids(in: e.text).first)
            #expect(e.text == "See [Agenda 1.pdf](\(AttachmentLink.url(id))).")
            #expect(NoteExport.fileName("../a/b", for: e.files.record(id)) == "a b.pdf")
            e.move(id, to: 0)
            #expect(e.text == "[Agenda 1.pdf](\(AttachmentLink.url(id)))See .")
            let p = pasteboard { $0.setString("1\t2", forType: .string); $0.setData(png(), forType: .png) }
            defer { p.releaseGlobally() }
            #expect(!e.page.pasteFiles(from: p))
        }
    }

    @Test func aSelectedImageIsDeletedMovedAndKeptFromBreaking() async throws {
        try await inWindow { model, _ in
            let e = try editor("one\n\ntwo\nthree", model)
            e.focusText()
            e.page.setSelectedRange(NSRange(location: 4, length: 0))
            e.add([.image(png())], at: NSRange(location: 4, length: 0))
            try await until { e.text.contains(AttachmentLink.prefix) }
            var (id, range) = try image(e)
            let md = AttachmentLink.markdown(id)
            #expect(e.text == "one\n\(md)\ntwo\nthree")
            #expect(e.page.selectedRange() == NSRange(location: NSMaxRange(range) + 1, length: 0))
            // ⌫ below it selects it instead of joining the lines; a second takes it away, with its line.
            e.page.deleteBackward(nil)
            #expect(e.page.selectedRange() == range && e.page.selectedImage?.id == id)
            let before = e.text
            e.move(id, to: (e.text as NSString).length)
            #expect(e.text == "one\ntwo\nthree\n\(md)\n")
            e.undo()
            #expect(e.text == before)
            e.redo()
            range = try image(e).range
            e.page.setSelectedRange(range)
            // Return goes on below.
            e.page.insertNewline(nil)
            #expect(e.text == "one\ntwo\nthree\n\(md)\n\n")
            e.page.setSelectedRange(range)
            e.page.deleteBackward(nil)
            #expect(e.text == "one\ntwo\nthree\n\n")
        }
    }

    @Test func aNoteLeftBehindIsLetGo() async throws {
        weak var left: NoteEditor?
        try await inWindow { model, _ in
            left = try editor("first", model)
            try await settle(200)
            #expect(left?.page.window != nil)
            for i in 0..<9 { _ = try editor("other", model, title: "Note \(i)"); try await settle(30) }
            try await settle(300)
            #expect(left == nil)
        }
    }

    @Test func onlyTheCursorsLineShowsMarkdown() async throws {
        try await inWindow { model, _ in
            let e = try editor("", model)
            e.add([.image(png())], at: NSRange())
            try await until { e.text.contains(AttachmentLink.prefix) }
            let range = try image(e).range, storage = try #require(e.page.textStorage)
            func size() -> CGFloat { (storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0 }
            e.focusText()
            e.page.setSelectedRange(NSRange(location: NSMaxRange(range) + 1, length: 0))
            #expect(size() < 1)
            e.page.setSelectedRange(NSRange(location: 4, length: 0))
            #expect(size() > 5)
            e.page.setSelectedRange(range)
            #expect(size() < 1)
        }
    }

    @Test func pastingFromAnotherNoteMakesTheImageThisNotesOwn() async throws {
        try await inWindow { model, _ in
            let first = try editor("", model)
            first.add([.image(png())], at: NSRange())
            try await until { first.text.contains(AttachmentLink.prefix) }
            let old = try image(first).id
            let second = try editor("a", model, title: "Other")
            let p = pasteboard { $0.setString(AttachmentLink.markdown(old), forType: .string) }
            defer { p.releaseGlobally() }
            second.page.setSelectedRange(NSRange(location: 1, length: 0))
            #expect(second.page.pasteFiles(from: p))
            let new = try image(second).id
            #expect(new != old && second.files.record(new)?.owner == RecordRef(.note, second.id))
            #expect(second.text == "a\n\(AttachmentLink.markdown(new))\n")
        }
    }

    @Test func paperKeepsWholeImages() async throws {
        let app = AppModel(library: library), store = try #require(app.attachments)
        let id = try #require(library.addNote("Tall", body: ""))
        let added = try await store.addImage(png(600, 2400), to: id)
        library.set(RecordRef(.note, id), ["title": "Tall"])
        let session = try #require(library.noteSession(id))
        session.edit(text: "above\n" + added.markdown + "\nbelow")
        session.save()
        let files = NoteFiles(app: app)
        (files.room, files.tallest) = (468, 300)
        await files.loadAll(in: session.text, scale: 2)
        let view = NotePrint.view(for: try #require(library.snapshot.note(id)), width: 468, files: files)
        #expect(files.shape(added.attachment.id).height == 300)
        #expect(view.frame.height > 340)
        // One at the very end leaves no empty space of its size after it.
        session.edit(text: added.markdown + "\n")
        session.save()
        #expect(NotePrint.view(for: try #require(library.snapshot.note(id)), width: 468, files: files).frame.height < 420)
        guard case .ready = files.picture(added.attachment.id, size: .init(width: 10, height: 10), scale: 1) else { return #expect(Bool(false), "not loaded") }
    }

    @Test func onlyWordsStillAsTheAgentLeftThemAreMarked() async throws {
        try await inWindow { model, _ in
            let e = try editor("first\n\nThe footer script is still slow today", model)
            e.flush()
            let ops = try library.store.pending()
            try library.store.acknowledge(Dictionary(uniqueKeysWithValues: ops.map { ($0.id, .applied(seq: 1)) }))
            var s = try #require(try library.store.record(RecordRef(.note, e.id)))
            s.fields[Schema.unreviewed] = 1
            s.seq += 1
            try library.store.apply(PullResponse(records: [s], cursor: s.seq, more: false))
            library.reload()
            #expect(library.snapshot.note(e.id)?.unreviewed == 1)
            let review = NoteReview(e.id, library: library, source: SampleRevisions(library: library))
            review.editor = e
            await review.start()
            #expect(review.agents == ["Claude Code"])
            let marked = e.page.marks.tints.map { (e.text as NSString).substring(with: $0.range) }
            #expect(marked.joined().contains("slow today") && !marked.joined().contains("footer"))
            // Typing above moves the marks with their words.
            e.page.setSelectedRange(NSRange(location: 0, length: 0))
            e.page.insertText("x", replacementRange: NSRange(location: NSNotFound, length: 0))
            #expect(e.page.marks.tints.map { (e.text as NSString).substring(with: $0.range) } == marked)
            // Keeping it leaves nothing marked or to undo, before it has synced.
            let id = try #require(review.history.items.first { $0.canKeep }?.id)
            review.keep(id)
            #expect(e.page.marks.tints.isEmpty && review.agents.isEmpty)
        }
    }

    /// A version set aside, put in place of the text: one step to undo, and dealt with.
    @Test func aVersionSetAsideCanBeUsedAndUndone() async throws {
        try await inWindow { model, _ in
            SampleData.fill(library)
            SampleData.markSynced(library)
            let note = try #require(library.snapshot.notes(in: .notes).first { $0.unreviewed > 0 && $0.conflicts > 0 })
            model.revealNote(note.id)
            let e = try #require(model.noteEditor), before = e.text
            let review = NoteReview(e.id, library: library, source: SampleRevisions(library: library))
            review.editor = e
            await review.start()
            let aside = try #require(review.history.items.first { $0.revision.kind == .conflict })
            await review.use(aside)
            #expect(e.text != before && e.text == e.page.string && e.text.contains("Leave this until next week."))
            #expect(library.snapshot.note(e.id)?.body == e.text, "saved at once")
            #expect(e.history.undos.last?.name == HistoryWords.use && library.toReview(note).conflicts == 0)
            let used = e.text
            e.undo()
            #expect(e.text == before && e.page.string == before)
            e.redo()
            #expect(e.text == used)
            e.undo()
            // An agent's edit still to review isn't kept by going back to a version from before it.
            let first = try #require(review.history.items.first { $0.revision.kind == .edit && $0.revision.actor.isUser })
            await review.use(first)
            #expect(e.text != before && library.toReview(note).edits == 1)
        }
    }

    /// The note for Nightly: closing where it's written keeps the words, leaving it lets go of them, and there's one a night.
    @Test func theNoteForNightlyIsKeptUntilItsLeft() throws {
        let suite = "NightlyDraftTests", was = NightlyDraft.store
        NightlyDraft.store = UserDefaults(suiteName: suite)
        defer { NightlyDraft.store = was; UserDefaults.standard.removePersistentDomain(forName: suite) }
        NightlyDraft.kept = nil
        let first = NightlyDraft(library)
        #expect(!first.canSave)
        first.text = "Read the bread note"
        let again = NightlyDraft(library)
        #expect(again.text == "Read the bread note" && again.left.isEmpty && library.nightlyNote == nil)
        #expect(again.save())
        #expect(library.nightlyNote?.body == "Read the bread note" && NightlyDraft.kept == nil)
        let change = NightlyDraft(library)
        #expect(!change.canSave && change.left == "Read the bread note")
        change.text = "Read the offsite note"
        #expect(change.save() && library.snapshot.notes.count { $0.kind == .nightlyNote } == 1 && library.nightlyNote?.body == "Read the offsite note")
        // Begun here, but another device has changed the note since.
        NightlyDraft(library).text = "Half a thought"
        #expect(NightlyDraft(library).text == "Half a thought")
        library.leaveNightlyNote("From the iPhone")
        #expect(NightlyDraft(library).text == "From the iPhone")
        #expect(NightlyDraft(library).takeBack() && library.nightlyNote == nil)
    }

    /// Decrypted copies are only mine to read, and go when they're done with.
    @Test func copiesOutsideTheStoreAreMineAloneAndDontStay() async throws {
        let files = FileManager.default
        func mode(_ url: URL) throws -> Int { try #require(files.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) }
        // As an earlier version left it.
        NoteOpened.clear()
        try files.createDirectory(at: NoteOpened.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let a = try NoteOpened.newFolder(), b = try NoteOpened.newFolder()
        #expect(try mode(NoteOpened.folder) == 0o700 && mode(a) == 0o700)

        func file(_ name: String, in folder: URL) throws -> URL { let url = folder.appending(path: name); try Data("x".utf8).write(to: url); return url }
        let look = NoteQuickLook()
        look.show(try file("one.txt", in: a), id: UUID(), from: nil)
        look.show(try file("two.txt", in: b), id: UUID(), from: nil)
        #expect(!files.fileExists(atPath: a.path) && files.fileExists(atPath: b.path))
        look.forget()
        #expect(look.url == nil && !files.fileExists(atPath: b.path))

        // Three promised: one fails naming only the folder, and it goes once the last is in the note.
        let folder = try NoteOpened.newFolder(), drop = NoteDrop(folder: folder, expected: 3)
        let one = try file("1.jpg", in: folder), two = try file("2.jpg", in: folder)
        drop.finished([one])
        drop.finished([folder])
        #expect(files.fileExists(atPath: two.path) && !files.fileExists(atPath: one.path))
        drop.finished([two])
        #expect(!files.fileExists(atPath: folder.path))

        _ = try file("late.txt", in: try NoteOpened.newFolder())
        #expect(AppModel(library: library, keychain: NoKeychain()).disconnect(eraseLocalData: false))
        #expect(!files.fileExists(atPath: NoteOpened.folder.path))
    }
}

private struct NoKeychain: ConnectionKeeping {
    func load() throws -> Connection? { nil }
    func save(_ connection: Connection) throws {}
    func delete() throws {}
}
