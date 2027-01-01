import BureauCore
import BureauEngine
import BureauKit
import SwiftUI
import Testing
import UIKit
@testable import Bureau

/// Editing a to-do and typing a new one: nothing typed is lost, changes made elsewhere survive, and each choice is one
/// undo step. One at a time, as they share the copy kept of a new to-do.
@Suite(.serialized) @MainActor
struct EditingTests {
    let library: Library
    let model: ScreenModel
    let undo = UndoManager()

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = ScreenModel(library: library)
        model.undo = undo
        DraftBackup.store = UserDefaults(suiteName: "EditingTests")
        DraftBackup.entries = [:]
    }

    private func add(_ title: String, _ fields: Fields = [:]) -> UUID {
        library.addTodo(title, at: .today(evening: false), fields: fields)!
    }

    private func todo(_ id: UUID) throws -> Todo { try #require(library.snapshot.todo(id)) }

    private func openCard(_ id: UUID) throws -> CardEditor {
        model.open(id)
        return try #require(model.card)
    }

    @Test func todayFoldsWhatIsNotInFocus() throws {
        let f = add("f"), a = add("a")
        library.setFocus([f], true)
        model.go(to: .today)
        #expect(model.content.allTodos.map(\.id) == [f] && model.content.rest?.count == 1)
        model.toggleRest()
        model.select(a)
        model.toggleRest()
        #expect(!model.isSelecting, "nothing stays selected out of sight")
        // One opened by a link or a notification shows, and folds away when it closes.
        _ = try openCard(a)
        #expect(model.content.allTodos.map(\.id) == [f, a])
        model.close()
        #expect(model.content.allTodos.map(\.id) == [f])
    }

    // MARK: The open card

    @Test(arguments: ["close", "leave", "scene", "complete", "duplicate", "when", "delete", "open another", "new", "select"])
    func whatIsTypedIsSavedBefore(_ command: String) throws {
        let id = add("Draft"), other = add("Other")
        let card = try openCard(id)
        card.title = "Final"
        card.notes = "Notes"
        switch command {
        case "close": model.close()
        case "leave": model.shown = nil
        case "scene": model.saveEdits()
        case "complete": model.toggleDone(id)
        case "duplicate": model.duplicate([id])
        case "when": model.setWhen([id], .anytime)
        case "delete": model.delete([id])
        case "open another": model.open(other)
        case "new": model.newTodo()
        default: model.select(other)
        }
        if command == "delete" {
            #expect(library.trash().allTodos.first?.title == "Final")
            #expect(model.openTodo == nil)
        } else {
            #expect(try todo(id).title == "Final")
            #expect(try todo(id).notes == "Notes")
        }
        if command == "duplicate" { #expect(library.snapshot.todos.count { $0.title == "Final" && $0.notes == "Notes" } == 2) }
    }

    @Test func aPauseInTypingSaves() async throws {
        let id = add("One")
        let card = try openCard(id)
        card.saveDelay = .milliseconds(10)
        card.title = "Two"
        for _ in 0..<100 where try todo(id).title != "Two" { try await Task.sleep(for: .milliseconds(20)) }
        #expect(try todo(id).title == "Two")
    }

    @Test func openingAndClosingWritesNothing() throws {
        let id = add("  Odd spaces ", ["notes": "x"])
        let before = try library.store.record(RecordRef(.todo, id))
        _ = try openCard(id)
        model.close()
        #expect(try library.store.record(RecordRef(.todo, id)) == before)
        #expect(!undo.canUndo)
    }

    @Test func changesMadeElsewhereSurviveMyEdit() throws {
        let id = add("Title", ["notes": "Old notes"])
        let card = try openCard(id)
        card.title = "My title"
        library.set(RecordRef(.todo, id), ["notes": "Agent's notes"])
        model.followLibrary()
        #expect(card.notes == "Agent's notes" && card.title == "My title")
        model.close()
        #expect(try todo(id).title == "My title")
        #expect(try todo(id).notes == "Agent's notes")
    }

    @Test func checklistsMergeItemByItem() {
        let a = ChecklistItem(title: "A"), b = ChecklistItem(title: "B"), c = ChecklistItem(title: "C")
        let mine = ChecklistItem(title: "Mine"), theirs = ChecklistItem(title: "Theirs")
        var checked = a
        checked.done = true
        // I added one and removed C; they checked A and added one after B.
        #expect(CardEditor.merge(mine: [a, mine, b], was: [a, b, c], now: [checked, b, theirs, c]) == [checked, mine, b, theirs])
        // They removed B, which I renamed: my words stay.
        var renamed = b
        renamed.title = "B2"
        #expect(CardEditor.merge(mine: [a, renamed], was: [a, b], now: [a]) == [a, renamed])
        #expect(CardEditor.merge(mine: [a, b], was: [a, b], now: [b]) == [b])
    }

    @Test func aTitleCannotBeTypedAway() throws {
        let id = add("Keep me")
        try openCard(id).title = "  "
        model.close()
        #expect(try todo(id).title == "Keep me")
    }

    @Test func undoingACommandKeepsTheTyping() throws {
        let id = add("One")
        try openCard(id).title = "Two"
        model.toggleDone(id)
        undo.undo()
        #expect(try todo(id).isOpen)
        #expect(try todo(id).title == "Two")
        undo.undo()
        #expect(try todo(id).title == "One")
    }

    @Test func theCardStaysWhereItWasUntilItCloses() throws {
        let id = add("One")
        _ = add("Two")
        _ = try openCard(id)
        model.setWhen([id], .day(library.today.adding(days: 3)))
        #expect(model.content.allTodos.map(\.title) == ["One", "Two"])
        model.close()
        #expect(model.content.allTodos.map(\.title) == ["Two"])
    }

    @Test func deletedElsewhereTheCardCloses() throws {
        let id = add("One")
        let card = try openCard(id)
        card.notes = "Typed"
        card.checklist = [ChecklistItem(title: "Item")]
        library.delete(RecordRef(.todo, id))
        model.followLibrary()
        #expect(model.openTodo == nil)
        #expect(library.trash().allTodos.first?.notes == "Typed")
        #expect(library.trash().allTodos.first?.checklist.map(\.title) == ["Item"])
    }

    // MARK: The checklist

    @Test func checklistKeys() throws {
        let id = add("List")
        let card = try openCard(id)
        card.addItem()
        let first = card.checklist[0].id
        card.checklist[0].title = "One"
        card.returnPressed(in: first)
        #expect(card.checklist.count == 2 && card.focus == .item(card.checklist[1].id))
        #expect(try todo(id).checklist.map(\.title) == ["One"])
        card.paste(["Two", "Three"], into: card.checklist[1].id)
        #expect(try todo(id).checklist.map(\.title) == ["One", "Two", "Three"])
        card.moveItem(first, to: 2)
        card.settled()
        #expect(try todo(id).checklist.map(\.title) == ["Two", "Three", "One"])
        card.toggleItem(first)
        #expect(try todo(id).checklist.last?.done == true)
        card.returnPressed(in: first)
        card.deletePressed(inEmpty: card.checklist[3].id)
        #expect(card.focus == .item(first) && card.checklist.count == 3)
        // Return in an empty item ends the list.
        card.addItem()
        card.returnPressed(in: card.checklist[3].id)
        #expect(card.focus == nil && card.checklist.count == 3)
    }

    // MARK: A new to-do

    private func draft(_ title: String) throws -> TodoDraft {
        model.newTodo()
        let d = try #require(model.draft)
        d.title = title
        return d
    }

    private func saved() throws -> Todo {
        model.close()
        return try #require(library.snapshot.todos.max { $0.id.uuidString < $1.id.uuidString })
    }

    @Test func theTitleIsUnderstood() throws {
        let area = try #require(library.addArea("Personal"))
        _ = try draft("Call the bank tomorrow 9am #Personal @errand !fri")
        let t = try saved()
        #expect(t.title == "Call the bank" && t.area == area && t.tags == ["errand"])
        #expect(t.when == library.today.adding(days: 1) && t.deadline != nil)
        #expect(model.when(of: t)?.reminder == TimeOfDay(hour: 9))
        undo.undo()
        #expect(library.snapshot.todos.isEmpty)
    }

    /// A date takes one with no list to the default area, and picking the Inbox keeps both the date and the Inbox.
    @Test func aDatedOneStaysInTheInboxOnlyWhenPicked() throws {
        let area = try #require(library.addArea("Personal")), tomorrow = library.today.adding(days: 1)
        _ = try draft("Call the bank tomorrow")
        let filed = try saved()
        #expect(filed.area == area && filed.when == tomorrow)
        _ = try draft("Call Mom tomorrow")
        model.choose(place: .inbox, for: EditorRequest(kind: .move, todos: [], isDraft: true))
        let kept = try saved()
        #expect(kept.title == "Call Mom" && kept.inInbox && kept.when == tomorrow)
    }

    @Test func aLastSatIsSaturdayAsDesigned() throws {
        let d = try draft("Ask Priya about the venue sat")
        let r = d.reading(in: library)
        #expect(r.title == "Ask Priya about the venue")
        #expect(r.phrases.map(\.text) == ["sat"])
        #expect(r.when?.when.day?.weekday(calendar: library.calendar) == 7)
        #expect(model.destinationText(d, r)?.hasPrefix("Goes to ") == true)
        d.title = "Enjoy the sun"
        #expect(d.reading(in: library).phrases.isEmpty)
    }

    @Test func recognisedWordsCanBeKeptAsText() throws {
        let d = try draft("Watch Someday tomorrow")
        let phrase = try #require(d.reading(in: library).phrases.last)
        d.keepAsText(phrase)
        #expect(d.reading(in: library).phrases.isEmpty)
        let t = try saved()
        #expect(t.title == "Watch Someday tomorrow" && t.when == library.today)
    }

    @Test func onlyADateIsStillText() throws {
        _ = try draft("#Nothing")
        #expect(try saved().title == "#Nothing")
    }

    @Test func pickersWorkBeforeTheToDoExists() throws {
        let project = try #require(library.addProject("Trip", area: nil))
        let d = try draft("Pack tomorrow")
        model.edit(.when)
        let r = try #require(model.editor)
        #expect(r.isDraft && model.values(of: r).first?.when?.when.day == library.today.adding(days: 1))
        model.choose(when: ParsedWhen(library.today.adding(days: 5)), for: r)
        #expect(d.title == "Pack")
        model.choose(reminder: TimeOfDay(hour: 18), for: r)
        model.choose(deadline: library.today.adding(days: 6), for: r)
        model.choose(place: .project(project), for: r)
        model.choose(tag: "travel", on: true, for: r)
        model.choose(rule: RepeatRule.parse("every week"), for: r)
        d.addItem()
        d.checklist[0].title = "Socks"
        #expect(library.snapshot.todos.isEmpty)
        let t = try saved()
        #expect(t.project == project && t.when == library.today.adding(days: 5) && t.deadline == library.today.adding(days: 6))
        #expect(t.tags == ["travel"] && t.isRepeating && t.checklist.map(\.title) == ["Socks"])
        #expect(model.when(of: t)?.reminder == TimeOfDay(hour: 18))
        undo.undo()
        #expect(library.snapshot.todos.isEmpty)
    }

    @Test func aTypedTimeKeepsThePickedDay() throws {
        let d = try draft("Call")
        d.when = ParsedWhen(library.today.adding(days: 4))
        d.title = "Call 6pm"
        #expect(d.reading(in: library).when == ParsedWhen(library.today.adding(days: 4), reminder: TimeOfDay(hour: 18)))
    }

    @Test func clearingTodayInTodayMakesItAnytime() throws {
        _ = try draft("Later")
        model.edit(.when)
        model.choose(when: nil, for: try #require(model.editor))
        let t = try saved()
        #expect(t.when == nil)
    }

    @Test func leavingTheAppKeepsTheNewToDoOpen() throws {
        _ = try draft("Half typed")
        model.saveEdits()
        #expect(library.snapshot.todos.map(\.title) == ["Half typed"])
        #expect(model.openTodo == library.snapshot.todos.first?.id && model.draft == nil)
    }

    @Test func leavingTheAppWithANewToDoForAnotherList() throws {
        _ = try draft("Buy milk tomorrow")
        model.saveEdits()
        #expect(library.snapshot.todos.map(\.title) == ["Buy milk"])
        #expect(!model.isEditing)
    }

    @Test func aTimeKeepsThisEvening() throws {
        let d = TodoDraft(placement: .today(evening: true), section: .plain, when: ParsedWhen(library.today, evening: true))
        d.title = "Call Mum 9pm"
        #expect(d.reading(in: library).when == ParsedWhen(library.today, evening: true, reminder: TimeOfDay(hour: 21)))
    }

    @Test func anEmptyItemWaitsForAPicker() throws {
        let card = try openCard(add("List"))
        card.addItem()
        let item = card.checklist[0].id
        model.edit(.when)
        card.fieldFocused(.item(item), false)
        #expect(card.checklist.map(\.id) == [item])
    }

    @Test func aNewToDoAtTheTopIsOneUndoStep() throws {
        let first = add("First")
        model.newTodo(at: .init(section: .plain, spot: .start, y: 0))
        try #require(model.draft).title = "Top"
        undo.removeAllActions()
        let id = try #require(model.commitDraft())
        #expect(model.session.content.allTodos.map(\.id) == [id, first])
        undo.undo()
        #expect(model.session.content.allTodos.map(\.id) == [first] && !undo.canUndo)
    }

    @Test func aNewToDoOutlivesACrash() async throws {
        let d = TodoDraft(placement: .inbox, section: .plain)
        d.saveDelay = .milliseconds(20)
        d.title = "Half typed sat"
        d.checklist = [ChecklistItem(title: "Item")]
        for _ in 0..<100 where DraftBackup.entries.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        DraftBackup.recover(into: library)
        let t = try #require(library.snapshot.todos.first)
        #expect(t.title == "Half typed sat" && t.checklist.map(\.title) == ["Item"])
        #expect(DraftBackup.entries.isEmpty)
        // One saved as usual leaves nothing behind.
        let other = try draft("Saved")
        other.backUp()
        #expect(DraftBackup.entries.count == 1)
        model.commitDraft()
        #expect(DraftBackup.entries.isEmpty)
    }

    /// Checked off, or moved away by another device: the card stays on screen until it's closed, then the row goes.
    @Test func aCardWhoseToDoLeavesTheList() throws {
        for leaves in [{ library.setWhen([$0], .anytime) }, { library.complete($0) }] as [(UUID) -> Void] {
            let id = add("One")
            _ = try openCard(id)
            leaves(id)
            model.followLibrary()
            #expect(model.openTodo == id && model.content.allTodos.contains { $0.id == id })
            model.close()
            #expect(!model.isEditing)
            #expect(model.content.allTodos.map(\.id) == model.session.content.allTodos.map(\.id))
        }
        #expect(!model.content.allTodos.contains { $0.isOpen })
    }

    @Test func anEmptyRowIsNotAChangeOfOrder() {
        let a = ChecklistItem(title: "A"), b = ChecklistItem(title: "B"), blank = ChecklistItem(title: "")
        #expect(CardEditor.merge(mine: [a, b, blank], was: [a, b], now: [b, a]) == [b, blank, a])
    }

    /// The card stays where it was opened, and the group its to-do moved to doesn't show an empty title meanwhile.
    @Test func aMovedToDosNewGroupWaits() throws {
        let project = try #require(library.addProject("Trip", area: nil)), id = add("One")
        model.go(to: .anytime)
        _ = try openCard(id)
        library.move([id], to: .project(project))
        model.followLibrary()
        #expect(model.content.allTodos.map(\.id) == [id])
        #expect(model.content.sections.allSatisfy { !$0.todos.isEmpty || $0.kind == .plain })
    }

    // MARK: Pickers on several to-dos

    @Test func eachChoiceIsOneUndoStepForAll() throws {
        let ids = [add("One", ["tags": .array(["home"])]), add("Two")]
        let project = try #require(library.addProject("Trip", area: nil))
        let r = EditorRequest(kind: .when, todos: ids), day = library.today.adding(days: 2)
        let choices: [(() -> Void, (Todo) -> Bool)] = [
            ({ model.choose(when: ParsedWhen(day), for: r) }, { $0.when == day }),
            ({ model.choose(reminder: TimeOfDay(hour: 8), for: r) }, { $0.reminder != nil }),
            ({ model.choose(deadline: day, for: r) }, { $0.deadline == day }),
            ({ model.choose(place: .project(project), for: r) }, { $0.project == project }),
            ({ model.choose(tag: "work", on: true, for: r) }, { $0.tags.contains("work") }),
            ({ model.choose(rule: RepeatRule.parse("every day"), for: r) }, { $0.isRepeating }),
        ]
        for (choose, holds) in choices {
            let before = library.snapshot
            choose()
            #expect(try ids.map(todo).allSatisfy(holds))
            undo.undo()
            #expect(library.snapshot == before)
        }
    }

    @Test func aReminderKeepsItsTimeOnANewDay() throws {
        let id = add("Call"), r = EditorRequest(kind: .when, todos: [id])
        model.choose(reminder: TimeOfDay(hour: 9, minute: 30), for: r)
        model.choose(when: ParsedWhen(library.today.adding(days: 3)), for: r)
        #expect(model.when(of: try todo(id)) == ParsedWhen(library.today.adding(days: 3), reminder: TimeOfDay(hour: 9, minute: 30)))
        model.setWhen([id], .day(library.today))
        #expect(model.when(of: try todo(id))?.reminder == TimeOfDay(hour: 9, minute: 30))
        model.choose(when: nil, for: r)
        #expect(try todo(id).reminder == nil && todo(id).when == nil)
    }

    // MARK: The keyboard, in a real window

    private func views<V: UIView>(_ type: V.Type, in view: UIView) -> [V] {
        ((view as? V).map { [$0] } ?? []) + view.subviews.flatMap { views(type, in: $0) }
    }

    @Test func typingInTheListItself() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: NavigationStack { ListScreen(model: model, list: .today, fillsWindow: true) }.environment(library))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        /// The field with the cursor, once it's the one expected.
        func field(_ label: String, _ text: String) async throws -> CardTextView {
            for _ in 0..<200 {
                if let v = views(CardTextView.self, in: window).first(where: \.isFirstResponder), v.accessibilityLabel == label, v.text == text { return v }
                try await Task.sleep(for: .milliseconds(30))
            }
            Issue.record("The cursor never got to \(label) “\(text)”")
            throw CancellationError()
        }
        model.newTodo()
        let title = try await field("Title", "")
        title.insertText("Buy bulbs tomorrow")
        #expect(model.draft?.title == "Buy bulbs tomorrow")
        #expect(title.inputAccessoryView != nil)
        // The bar's Checklist, then Return and Backspace, with the cursor following.
        model.draft?.addItem()
        try await field("Checklist Item", "").insertText("One")
        try await field("Checklist Item", "One").insertText("\n")
        let second = try await field("Checklist Item", "")
        #expect(model.draft?.checklist.count == 2)
        second.deleteBackward()
        _ = try await field("Checklist Item", "One")
        #expect(model.draft?.checklist.count == 1)
        model.draft?.focus = .title
        let again = try await field("Title", "Buy bulbs tomorrow")
        // Undo with the cursor in a card takes back typing first, then what was done before it.
        let outer = try #require(again.next?.undoManager)
        nonisolated(unsafe) var undone = false
        outer.registerUndo(withTarget: again) { _ in undone = true }
        again.undoManager?.undo()
        #expect(undone && again.text == "Buy bulbs tomorrow")
        again.insertText("\n")
        #expect(model.draft == nil)
        let t = try #require(library.snapshot.todos.first)
        #expect(t.title == "Buy bulbs" && t.checklist.map(\.title) == ["One"])
    }

    /// A keyboard's own key presses can't be sent from here, so this runs what the picker registered for them.
    @Test func aPickersKeys() async throws {
        let id = add("Call"), scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: Color.clear.modifier(EditorPresenter(model: model)).environment(library))
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func wait(_ what: String, _ done: () -> Bool) async throws {
            for _ in 0..<200 { if done() { return }; try await Task.sleep(for: .milliseconds(30)) }
            Issue.record("Never happened: \(what)")
            throw CancellationError()
        }
        func press(_ input: String) async throws {
            var catcher: UIResponder?
            try await wait("the picker taking keys") {
                catcher = window.rootViewController?.presentedViewController.flatMap { views(KeyCatcher.Catcher.self, in: $0.view).first(where: \.isFirstResponder) }
                return catcher != nil
            }
            let command = try #require(catcher?.keyCommands?.first { $0.input == input })
            _ = catcher?.perform(command.action, with: command)
        }
        model.edit(.when, [id])
        try await press(UIKeyCommand.inputEscape)
        try await wait("Escape closing the picker") { model.editor == nil && window.rootViewController?.presentedViewController == nil }
        let before = try model.when(of: todo(id))
        #expect(before?.evening != true)
        model.edit(.when, [id])
        for _ in 0..<2 {
            try await press(UIKeyCommand.inputDownArrow)
            try await Task.sleep(for: .milliseconds(100))
        }
        try await press("\r")
        try await wait("Return choosing This Evening") { model.editor == nil }
        #expect(try model.when(of: todo(id)) == ParsedWhen(library.today, evening: true))
    }
}
