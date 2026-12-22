import AppKit
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import SwiftUI
import Testing
import UserNotifications
@testable import BureauMac

/// What's typed in a card, a header or a new to-do: saved without being asked, never lost, and one undo step a burst.
@MainActor
struct EditingTests {
    let library: Library
    let model: WindowModel
    let undo = UndoManager()

    init() throws {
        library = Library(store: try ReplicaStore(actor: .user(device: "test"), node: "test"))
        model = WindowModel(library: library)
        model.undo = undo
    }

    /// Opens a to-do for today, with its card's text.
    private func opened(_ title: String, notes: String = "") throws -> (UUID, RecordText) {
        let id = try #require(library.addTodo(title, at: .today(evening: false), fields: notes.isEmpty ? [:] : ["notes": .string(notes)]))
        model.go(to: .today)
        model.open(id)
        return (id, try #require(model.cardText))
    }

    /// Ends the undo group AppKit would at the end of the event.
    private func endEvent() { while undo.groupingLevel > 0 { undo.endUndoGrouping() } }

    private func until(_ condition: () -> Bool) async throws {
        for _ in 0..<200 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        #expect(condition())
    }

    // MARK: Autosave

    @Test func typingIsSavedShortlyAfterItStopsAsOneUndoStep() async throws {
        let (id, text) = try opened("a", notes: "old")
        text.saveDelay = .milliseconds(20)
        for typed in ["old o", "old on"] {
            text.shown.notes = typed
            try await until { library.snapshot.todo(id)?.notes == typed }
        }
        #expect(!undo.canUndo, "undo is the field's own while typing")
        text.shown.notes = "old one"
        model.collapse()
        #expect(library.snapshot.todo(id)?.notes == "old one")
        #expect(undo.undoActionName == "Change Notes")
        undo.undo()
        #expect(library.snapshot.todo(id)?.notes == "old")
        #expect(!undo.canUndo)
        undo.redo()
        #expect(library.snapshot.todo(id)?.notes == "old one")
    }

    @Test func aChangeFromElsewhereNeverReplacesWhatIsBeingTyped() throws {
        let (id, text) = try opened("a", notes: "old")
        text.shown.notes = "mine"
        library.set(RecordRef(.todo, id), ["title": "theirs", "notes": "theirs"])
        text.follow()
        #expect(text.shown.title == "theirs", "nothing typed there")
        #expect(text.shown.notes == "mine")
        text.finish()
        #expect(library.snapshot.todo(id)?.notes == "mine")

        // Once saved, a later change elsewhere shows and isn't written over.
        library.set(RecordRef(.todo, id), ["notes": "later"])
        text.follow()
        #expect(text.shown.notes == "later")
        model.collapse()
        #expect(library.snapshot.todo(id)?.notes == "later")
    }

    @Test func savingWhileTypingKeepsTheSpaceJustTyped() async throws {
        let (id, text) = try opened("a")
        text.saveDelay = .milliseconds(10)
        text.shown.title = "Buy "
        try await until { library.snapshot.todo(id)?.title == "Buy" }
        text.follow()
        #expect(text.shown.title == "Buy ")
        text.shown.title = ""
        model.collapse()
        #expect(library.snapshot.todo(id)?.title == "Buy", "a title can't be typed away")
    }

    @Test func aBlankChecklistItemIsKeptWhileTypedInButNotSaved() throws {
        let (id, text) = try opened("a")
        let one = ChecklistItem(title: "one"), blank = ChecklistItem(title: "")
        text.shown.checklist = [one, blank]
        text.finish([.checklist])
        #expect(text.shown.checklist == [one, blank])
        #expect(library.snapshot.todo(id)?.checklist == [one])
        text.dropBlankItems(except: blank.id)
        #expect(text.shown.checklist.count == 2)
        text.dropBlankItems(except: nil)
        #expect(text.shown.checklist == [one])
    }

    @Test func quittingSavesTheCardTheHeaderAndTheDraft() throws {
        let p = try #require(library.addProject("P", area: nil))
        let (id, text) = try opened("a")
        text.shown.notes = "three paragraphs"
        model.saveEdits()
        #expect(library.snapshot.todo(id)?.notes == "three paragraphs")

        model.go(to: .project(p))
        try #require(model.headerText).shown.notes = "goals"
        model.newTodo()
        model.draft?.notes = "no title yet"
        model.saveEdits()
        #expect(library.snapshot.project(p)?.notes == "goals")
        let made = try #require(library.snapshot.todos.first { $0.project == p })
        #expect(made.title.isEmpty && made.notes == "no title yet")
    }

    @Test func leavingAProjectSavesItsHeaderToThatProject() throws {
        let p = try #require(library.addProject("P", area: nil)), q = try #require(library.addProject("Q", area: nil))
        model.go(to: .project(p))
        try #require(model.headerText).shown.title = "Renamed"
        model.go(to: .project(q))
        #expect(library.snapshot.project(p)?.title == "Renamed")
        #expect(library.snapshot.project(q)?.title == "Q")
        #expect(model.headerText?.shown.title == "Q")
    }

    @Test func quittingSavesAQuickEntryDraft() throws {
        let draft = QuickEntryDraft()
        #expect(!draft.save(to: library))
        draft.text = "call the bank tomorrow"
        #expect(draft.save(to: library))
        #expect(library.snapshot.todos.map(\.title) == ["call the bank"])
        #expect(draft.text.isEmpty)
        draft.fill(try #require(CapturedItem(title: "A page", links: [])))
        #expect(!draft.isEdited, "Autofill's own text isn't mine to lose")
        draft.notes = "read this"
        #expect(draft.isEdited)
    }

    // MARK: Commands act on the text on screen

    @Test func convertingToAProjectTakesTheNotesJustTyped() throws {
        let (_, text) = try opened("Trip")
        text.shown.notes = "just typed"
        model.convertToProject()
        #expect(library.snapshot.projects.first?.notes == "just typed")
    }

    @Test func completingARepeatingToDoCopiesTheTitleJustTyped() throws {
        let (id, text) = try opened("old")
        library.set(RecordRef(.todo, id), ["repeat": RepeatRule.parse("every day")?.value ?? nil])
        text.shown.title = "new"
        model.complete()
        #expect(library.snapshot.todos.map(\.title) == ["new", "new"])
    }

    @Test func undoingACommandKeepsWhatWasTypedBeforeIt() throws {
        let (id, text) = try opened("a")
        endEvent()
        text.shown.notes = "typed"
        model.complete()
        endEvent()
        undo.undo()
        #expect(library.snapshot.todo(id)?.isOpen == true)
        #expect(library.snapshot.todo(id)?.notes == "typed")
        undo.undo()
        #expect(library.snapshot.todo(id)?.notes == "")
    }

    // MARK: The open card stays put

    @Test func theOpenToDoStaysWhereItIsUntilItsCardCloses() throws {
        for t in ["a", "b", "c"] { library.addTodo(t, at: .today(evening: false)) }
        model.go(to: .today)
        let b = model.content.allTodos[1].id
        model.open(b)
        model.setWhen(.day(library.today.adding(days: 1, calendar: library.calendar)))
        #expect(model.content.allTodos.map(\.title) == ["a", "b", "c"])
        #expect(model.expanded == b)
        model.toggleDone(b)
        model.logCompleted()
        #expect(model.content.allTodos.map(\.title) == ["a", "b", "c"])
        model.collapse()
        #expect(model.content.allTodos.map(\.title) == ["a", "c"])
        #expect(!model.isEditing && model.selection.isEmpty)
    }

    @Test func theOnlyToDoOfASectionKeepsItsSection() throws {
        library.addTodo("a", at: .today(evening: false))
        let b = try #require(library.addTodo("b", at: .today(evening: true)))
        model.go(to: .today)
        model.open(b)
        model.setWhen(.someday)
        #expect(model.content.sections.map(\.kind) == [.plain, .evening])
        #expect(model.content.sections.last?.todos.map(\.title) == ["b"])
        model.setWhen(.day(library.today))
        #expect(model.content.allTodos.map(\.title) == ["a", "b"], "once, not in both sections")
    }

    @Test func noCardIsOpenForAToDoThatIsNotShown() throws {
        let (id, _) = try opened("a")
        library.delete(RecordRef(.todo, id))
        #expect(model.expanded == nil && !model.isEditing)

        let other = try #require(library.addTodo("elsewhere", at: .inbox))
        model.expanded = other
        #expect(model.expanded == nil)
        model.open(other)
        #expect(model.list == .inbox && model.expanded == other, "opens in its own list")
        model.searchText = "else"
        #expect(model.expanded == nil, "search results have no cards")
        model.open(other)
        #expect(!model.isSearching && model.expanded == other)
    }

    // MARK: Making to-dos

    @Test func aNewRepeatingToDoStartsEmptyAndGoesIfLeftBlank() throws {
        model.go(to: .inbox)
        model.newRepeatingTodo()
        #expect(model.cardText?.shown.title == "")
        #expect(model.popover?.kind == .repeatRule)
        model.collapse()
        #expect(library.snapshot.todos.isEmpty && library.trashCount == 0)

        model.newRepeatingTodo()
        model.cardText?.shown.title = "water plants"
        model.collapse()
        #expect(library.snapshot.todos.map(\.title) == ["water plants"])
    }

    @Test func aDraftWithOnlyNotesIsKept() {
        model.go(to: .inbox)
        model.newTodo()
        model.draft?.notes = "a thought"
        model.commitDraft()
        #expect(library.snapshot.todos.map(\.notes) == ["a thought"])
    }

    @Test(arguments: [ListID.inbox, .today]) func pastedAndMovedToDosGoBelowTheSelection(_ list: ListID) throws {
        let place: TodoPlacement = list == .today ? .today(evening: false) : .inbox
        for t in ["a", "b", "c"] { library.addTodo(t, at: place) }
        let x = try #require(library.addTodo("x", at: .someday))
        model.go(to: list)
        let a = model.content.allTodos[0].id, c = model.content.allTodos[2].id
        model.session.place([x], at: place, after: a)
        #expect(model.content.allTodos.map(\.title) == ["a", "x", "b", "c"])
        // Moved below one that's moving too: they go where that one was.
        model.session.place([c, a], at: place, after: a)
        #expect(model.content.allTodos.map(\.title) == ["c", "a", "x", "b"])
    }

    @Test func pastingBesideALaterToDoJoinsItsProject() throws {
        let p = try #require(library.addProject("P", area: nil))
        let day = library.today.adding(days: 3, calendar: library.calendar)
        let t = try #require(library.addTodo("t", at: .project(p), fields: ["when": .string(day.description)]))
        let x = try #require(library.addTodo("x", at: .inbox))
        model.go(to: .project(p))
        model.session.place([x], at: model.placement(beside: try #require(library.snapshot.todo(t))).placement, after: t)
        #expect(model.content.allTodos.map(\.title) == ["t", "x"])
        #expect(library.snapshot.todo(x)?.when == day)
    }

    // MARK: Pickers

    @Test func arrowsMoveThePickersHighlight() {
        #expect(PickerKeys.step(from: nil, by: 1, count: 3) == 0)
        #expect(PickerKeys.step(from: nil, by: -1, count: 3) == 2)
        #expect(PickerKeys.step(from: 2, by: 1, count: 3) == 0)
        #expect(PickerKeys.step(from: 0, by: -1, count: 3) == 2)
        #expect(PickerKeys.step(from: 9, by: -1, count: 3) == 1, "rows went while filtering")
        #expect(PickerKeys.step(from: 0, by: 1, count: 0) == nil)
    }

    @Test func theTagTypedComesBeforeOthersContainingIt() {
        let all = ["errand", "homework", "Work"]
        #expect(TagPicker.rows(typed: "", all: all).map(\.tag) == all)
        #expect(TagPicker.rows(typed: "work", all: all) == [.init(tag: "Work"), .init(tag: "homework")])
        #expect(TagPicker.rows(typed: "err", all: all) == [.init(tag: "err", isNew: true), .init(tag: "errand")])
    }

    @Test func theCalendarStartsOnTheLocalesFirstWeekday() {
        var cal = Calendar(identifier: .gregorian)
        cal.firstWeekday = 2
        // February 2026 starts on a Sunday.
        let cells = MonthGrid.cells(of: Day(year: 2026, month: 2, day: 14), calendar: cal)
        #expect(cells.prefix { $0 == nil }.count == 6)
        #expect(cells.compactMap { $0 }.count == 28)
        cal.firstWeekday = 1
        #expect(MonthGrid.cells(of: Day(year: 2026, month: 2, day: 14), calendar: cal).first == Day(year: 2026, month: 2, day: 1))
    }

    // MARK: Times, search, shortcuts

    @Test func timesFollowTheSystemsClock() throws {
        let cal = Calendar.current
        let six = try #require(cal.date(bySettingHour: 18, minute: 0, second: 0, of: Date()))
        #expect(DayText.time(six, locale: Locale(identifier: "en_US")) == "6pm")
        #expect(DayText.time(six, locale: Locale(identifier: "en_GB")) == "18:00")
        let today = Day(six, calendar: cal)
        #expect(DayText.when(today, reminder: six, today: today, calendar: cal) == "Today at " + DayText.time(six))
        #expect(DayText.when(ParsedWhen(today, reminder: TimeOfDay(hour: 18)), today: today, calendar: cal) == "Today at " + DayText.time(six))
    }

    @Test func aLooseAnytimeToDoIsFoundUnderAnytime() {
        library.addTodo("roses", at: .anytime)
        #expect(SearchGroup.make(library.search("roses"), library: library).map(\.list) == [.anytime])
    }

    @Test func theMenuShowsTheShortcutInSettings() {
        #expect(HotKey.Combo.quickEntry.menuShortcut == KeyboardShortcut(.space, modifiers: [.control, .option]))
        #expect(HotKey.Combo.autofill.menuShortcut == KeyboardShortcut(.space, modifiers: [.control, .option, .shift]))
        #expect(HotKey.Combo(keyCode: 96, modifiers: HotKey.Combo.quickEntry.modifiers).menuShortcut == nil, "F5")
    }

    @Test func keypadEnterOpensTheSelectedToDo() throws {
        let id = try #require(library.addTodo("a", at: .inbox))
        model.go(to: .inbox)
        model.selection = [id]
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        final class Table: NSTableView { override var acceptsFirstResponder: Bool { true } }
        let table = Table()
        window.contentView = table
        window.makeFirstResponder(table)
        model.window = window
        let enter = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .numericPad, timestamp: 0,
                                                  windowNumber: window.windowNumber, context: nil, characters: "\u{3}",
                                                  charactersIgnoringModifiers: "\u{3}", isARepeat: false, keyCode: 76))
        #expect(model.handle(enter))
        #expect(model.expanded == id)
    }

    // MARK: Reminders and disconnecting

    @Test func aReminderFiresAtTheSameMomentInAnyTimeZone() throws {
        let id = try #require(library.addTodo("a", at: .inbox))
        library.remind(id, at: Date(timeIntervalSince1970: (Date().timeIntervalSince1970 + 86_400).rounded()))
        let item = try #require(library.reminderPlan().items.first)
        let trigger = try #require(Reminders.request(for: item).trigger as? UNCalendarNotificationTrigger)
        #expect(trigger.dateComponents.timeZone != nil)
        #expect(trigger.nextTriggerDate() == item.date)
    }

    @Test func disconnectingFailsWhenTheTokenCannotBeDeleted() {
        struct Stuck: ConnectionKeeping {
            func load() throws -> Connection? { nil }
            func save(_ connection: Connection) throws {}
            func delete() throws { throw ConnectionKeychain.Failure.keychain(-1) }
        }
        let app = AppModel(library: library, keychain: Stuck())
        #expect(throws: ConnectionKeychain.Failure.self) { try app.disconnect(eraseLocalData: false) }
        #expect(app.library != nil, "still connected")
    }

    // MARK: Filters

    /// Today: a, b (errand), c, d (errand), filtered to errands.
    private func filtered() throws -> (UUID, UUID) {
        for (t, tag) in [("a", ""), ("b", "errand"), ("c", ""), ("d", "errand")] {
            library.addTodo(t, at: .today(evening: false), fields: tag.isEmpty ? [:] : ["tags": .array([.string(tag)])])
        }
        model.go(to: .today)
        model.tagFilter = "errand"
        let shown = model.content.allTodos
        #expect(shown.map(\.title) == ["b", "d"])
        return (shown[0].id, shown[1].id)
    }

    @Test func movingInAFilteredListPassesTheHiddenRows() throws {
        let (b, d) = try filtered()
        model.selection = [d]
        model.moveSelection(up: true)
        #expect(model.content.allTodos.map(\.id) == [d, b])
        #expect(model.wholeContent.allTodos.map(\.title) == ["a", "d", "b", "c"])
        model.moveSelection(up: true)
        #expect(model.wholeContent.allTodos.map(\.title) == ["a", "d", "b", "c"], "already first of those shown")
        endEvent()
        undo.undo()
        #expect(model.content.allTodos.map(\.id) == [b, d], "one step")
    }

    @Test func deletingPrintingAndNewToDosGoByTheFilteredList() throws {
        let (b, d) = try filtered()
        #expect(!PrintList.attributedText(for: model).string.contains("☐  a"))
        model.selection = [b]
        model.delete()
        #expect(model.selection == [d])
        model.newTodo()
        model.draftTitleChanged("new")
        let id = try #require(model.commitDraft())
        #expect(library.snapshot.todo(id)?.tags == ["errand"])
        #expect(model.content.allTodos.map(\.id) == [d, id] || model.content.allTodos.map(\.id) == [id, d])
        model.go(to: .inbox)
        #expect(model.tagFilter == nil)
    }

    @Test func theOpenCardStaysWhenTheFilterWouldHideIt() throws {
        let (b, _) = try filtered()
        model.open(b)
        model.applyTags(["errand"], adding: false)
        #expect(model.content.allTodos.map(\.title) == ["b", "d"])
        #expect(model.expanded == b)
        model.collapse()
        #expect(model.content.allTodos.map(\.title) == ["d"])
    }

    // MARK: Reminders and When

    @Test func choosingAnotherDayKeepsTheRemindersTime() throws {
        let cal = library.calendar, tomorrow = library.today.adding(days: 1, calendar: cal)
        func at(_ hour: Int, _ day: Day) -> Date { cal.date(bySettingHour: hour, minute: 0, second: 0, of: day.date(calendar: cal))! }
        let id = try #require(library.addTodo("a", at: .today(evening: false)))
        library.remind(id, at: at(15, library.today))
        model.go(to: .today)
        model.selection = [id]
        model.choose(ParsedWhen(tomorrow))
        #expect(library.snapshot.todo(id)?.when == tomorrow)
        #expect(library.snapshot.todo(id)?.reminder == at(15, tomorrow))
        model.go(to: .upcoming)
        model.selection = [id]
        model.choose(ParsedWhen(tomorrow, reminder: TimeOfDay(hour: 9)))
        #expect(library.snapshot.todo(id)?.reminder == at(9, tomorrow))
        model.choose(.someday)
        #expect(library.snapshot.todo(id)?.reminder == nil)
    }

    @Test func clearingWhenClearsTheReminderOfAToDoThatLeavesTheList() throws {
        let id = try #require(library.addTodo("a", at: .today(evening: false)))
        library.remind(id, at: Date().addingTimeInterval(60))
        model.go(to: .today)
        model.selection = [id]
        model.clearWhen()
        #expect(library.snapshot.todo(id)?.when == nil && library.snapshot.todo(id)?.reminder == nil)
    }

    // MARK: Cards

    @Test func addChecklistOnARowOpensItWithANewItem() throws {
        let id = try #require(library.addTodo("a", at: .inbox))
        model.go(to: .inbox)
        model.selection = [id]
        model.addChecklistItem()
        #expect(model.expanded == id)
        #expect(model.cardText?.shown.checklist.map(\.id) == [try #require(model.focusingItem)])
    }

    @Test func aChecklistItemCanBeDraggedToEitherEnd() {
        let items = ["a", "b", "c"].map { ChecklistItem(title: $0) }
        func moved(_ from: Int, _ to: Int) -> [String]? { ChecklistEditor.moving(items[from].id, onto: items[to].id, in: items)?.map(\.title) }
        #expect(moved(0, 2) == ["b", "c", "a"])
        #expect(moved(0, 1) == ["b", "a", "c"])
        #expect(moved(2, 0) == ["c", "a", "b"])
        #expect(moved(1, 1) == nil)
    }

    @Test func aTitleOfSeveralLinesShowsAsOneAndIsNotRewritten() throws {
        let (id, text) = try opened("milk\neggs")
        #expect(text.shown.title == "milk eggs")
        model.collapse()
        #expect(library.snapshot.todo(id)?.title == "milk\neggs")
    }

    @Test func aWindowLeavesAListDeletedElsewhere() throws {
        let p = try #require(library.addProject("P", area: nil))
        model.go(to: .project(p))
        library.deleteList(RecordRef(.project, p))
        model.leaveIfListIsGone()
        #expect(model.list == .today)
    }

    // MARK: Search, Quick Entry, windows

    @Test func printingASearchPrintsItsResults() throws {
        let p = try #require(library.addProject("Garden", area: nil))
        library.addTodo("water roses", at: .project(p))
        library.addTodo("other", at: .today(evening: false))
        model.searchText = "roses"
        let text = PrintList.attributedText(for: model).string
        #expect(text.contains("Garden\n☐  water roses\n") && !text.contains("other"))
        model.go(to: .allProjects)
        #expect(PrintList.attributedText(for: model).string.contains("Garden"))
    }

    @Test func typingOverAFilledInTitleMakesItMine() throws {
        let draft = QuickEntryDraft()
        draft.fill(try #require(CapturedItem(title: "Quarterly report", links: [])))
        draft.text = "Quarterly reports"
        draft.textChanged()
        #expect(draft.literal != nil)
        draft.text = "call Bob tomorrow"
        draft.textChanged()
        #expect(draft.literal == nil)
        #expect(draft.parsed(in: library).title == "call Bob")
    }

    @Test func aMenuCommandWithNoWindowWaitsForOne() throws {
        let app = AppModel(library: library)
        var opened = 0
        app.run({ $0.newTodo() }) { opened += 1 }
        #expect(opened == 1)
        let command = try #require(app.takePendingCommand())
        command(model)
        #expect(model.draft != nil && app.takePendingCommand() == nil)
    }

    @Test func specialKeysHaveNames() {
        #expect(HotKey.Combo.keyName(96) == "F5")
        #expect(HotKey.Combo.keyName(123) == "←")
        #expect(HotKey.Combo.keyName(49) == "Space")
    }
}
