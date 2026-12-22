import BureauCore
import BureauEngine
import Foundation
import Testing
@testable import BureauKit

/// Taking away a blank note, an undone creation or an unused repeat copy never hides what another device wrote in it, whichever
/// of the two reaches the server first.
@MainActor
struct DiscardTests {
    let server = try! ServerStore()
    let mac: SyncDevice, phone: SyncDevice
    let onMac: Library, onPhone: Library

    init() throws {
        mac = try SyncDevice("mac", server: server)
        phone = try SyncDevice("phone", server: server)
        (onMac, onPhone) = (Library(store: mac.store), Library(store: phone.store))
    }

    private func sync(_ devices: SyncDevice...) async {
        for d in devices { await d.engine.syncNow() }
        onMac.reload()
        onPhone.reload()
    }

    /// Shown in the notes, or at least in the Trash to be put back, on both.
    private func isFound(_ id: UUID, _ words: String) -> Bool {
        [onMac, onPhone].allSatisfy { l in
            l.snapshot.note(id)?.body.contains(words) ?? false
                || l.trashedStates(.note).contains { $0.ref.id == id && $0.fields[Schema.body]?.string?.contains(words) ?? false } && l.trashCount == 1
        }
    }

    @Test(arguments: [true, false]) func aBlankNoteWrittenInElsewhereStaysWhenItsClosed(phoneFirst: Bool) async throws {
        let id = try #require(onMac.addNote())
        let open = try #require(onMac.noteSession(id))
        open.opened()
        await sync(mac, phone)
        let there = try #require(onPhone.noteSession(id))
        there.edit(text: "from the phone\n")
        there.save()
        open.close()
        if phoneFirst { await sync(phone, mac, phone) } else { await sync(mac, phone, mac) }
        #expect(onMac.snapshot.note(id)?.body == "from the phone\n" && onPhone.snapshot.note(id)?.body == "from the phone\n")
    }

    @Test func aBlankNoteNobodyElseHasSeenGoes() throws {
        let id = try #require(onMac.addNote())
        let open = try #require(onMac.noteSession(id))
        open.opened()
        open.close()
        #expect(onMac.snapshot.note(id) == nil && onMac.trashCount == 0)
    }

    /// Nothing says a new blank note is worth sending until it's written in, so it can still go without a trace.
    @Test func aBlankNoteDoesntAskToBeSent() throws {
        var sends = 0
        onMac.onLocalChange = { sends += 1 }
        let id = try #require(onMac.addNote())
        #expect(sends == 0)
        let open = try #require(onMac.noteSession(id))
        open.edit(text: "x")
        open.save()
        #expect(sends == 1)
    }

    @Test(arguments: [true, false]) func undoingANewNoteKeepsWhatAnotherDeviceWrote(phoneFirst: Bool) async throws {
        let undo = UndoManager()
        let id = try #require(onMac.addNote("", undo: undo))
        await sync(mac, phone)
        let there = try #require(onPhone.noteSession(id))
        there.edit(text: "from the phone\n")
        there.save()
        undo.undo()
        #expect(onMac.snapshot.note(id) == nil)
        if phoneFirst { await sync(phone, mac, phone) } else { await sync(mac, phone, mac) }
        #expect(isFound(id, "from the phone"))
        // Put back, and deleted again as anything is, it's still in the Trash.
        onMac.putBack([id])
        #expect(onMac.snapshot.note(id)?.body == "from the phone\n")
        onMac.delete(RecordRef(.note, id))
        #expect(onMac.trashCount == 1)
    }

    /// Already here when it's undone: it's no longer only mine to take back, so it goes to the Trash like anything else.
    @Test func undoingATodoAnotherDeviceChangedPutsItInTheTrash() async throws {
        let undo = UndoManager()
        let id = try #require(onMac.addTodo("Milk", at: .inbox, undo: undo))
        await sync(mac, phone)
        onPhone.set(RecordRef(.todo, id), ["notes": "Two bottles"])
        await sync(phone, mac)
        undo.undo()
        #expect(onMac.snapshot.todo(id) == nil && onMac.trashCount == 1)
        undo.redo()
        #expect(onMac.snapshot.todo(id)?.notes == "Two bottles")
    }

    /// Another device wrote all of it anew at once, so its own clock is the only one left on the fields.
    @Test func undoingWhatAnotherDeviceRewrotePutsItInTheTrash() async throws {
        let undo = UndoManager()
        let id = try #require(onMac.addArea("Home", undo: undo)), ref = RecordRef(.area, id)
        await sync(mac, phone)
        let fields = try #require(try phone.store.record(ref)).fields
        onPhone.set(ref, fields.merging(["title": "House"]) { $1 })
        await sync(phone, mac)
        undo.undo()
        #expect(onMac.trashCount == 1)
    }

    @Test(arguments: [true, false]) func undoingATodoAnotherDeviceIsChangingKeepsItInTheTrash(phoneFirst: Bool) async throws {
        let undo = UndoManager()
        let id = try #require(onMac.addTodo("Milk", at: .inbox, undo: undo))
        await sync(mac, phone)
        onPhone.set(RecordRef(.todo, id), ["notes": "Two bottles"])
        undo.undo()
        if phoneFirst { await sync(phone, mac, phone) } else { await sync(mac, phone, mac) }
        for l in [onMac, onPhone] { #expect(l.trashedStates(.todo).map(\.ref.id) == [id] && l.trashCount == 1) }
    }

    @Test(arguments: [true, false]) func aRepeatsNextCopyChangedElsewhereIsKept(phoneFirst: Bool) async throws {
        let rule = RepeatRule(interval: 1, unit: .week)
        let id = try #require(onMac.addTodo("Bins", at: .today(evening: false), fields: ["repeat": rule.value]))
        onMac.complete(id)
        await sync(mac, phone)
        let copy = try #require(onPhone.snapshot.todos.first { $0.isOpen })
        onPhone.set(copy.ref, ["notes": "And the green one"])
        onMac.reopen(id)
        #expect(onMac.snapshot.todo(copy.id) == nil && onMac.trashCount == 0)
        if phoneFirst { await sync(phone, mac, phone) } else { await sync(mac, phone, mac) }
        for l in [onMac, onPhone] { #expect(l.trashedStates(.todo).map(\.ref.id) == [copy.id] && l.trashCount == 1) }
    }
}
