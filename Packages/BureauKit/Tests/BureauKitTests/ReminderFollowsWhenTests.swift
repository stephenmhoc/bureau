import BureauCore
import Foundation
import Testing
@testable import BureauKit

/// A reminder keeps its time and follows a change of When.
extension LibraryTests {
    private func at(_ day: Day, _ hour: Int) -> Date { calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day.date(calendar: calendar))! }

    @Test func aReminderFollowsWhen() throws {
        let undo = UndoManager()
        undo.groupsByEvent = false
        let id = try #require(library.addTodo("r", at: .today(evening: false), fields: ["reminder": .string(ISO.string(at(today, 18)))]))
        let tomorrow = today.adding(days: 1, calendar: calendar)
        undo.beginUndoGrouping()
        library.setWhen([id], .day(tomorrow), undo: undo)
        undo.endUndoGrouping()
        #expect(try todo(id).reminder == at(tomorrow, 18))
        undo.undo()
        #expect(try todo(id).reminder == at(today, 18))
        // The same time by the clock across the change to summer time.
        let spring = Day(year: 2027, month: 3, day: 20)
        library.move([id], to: .day(spring))
        #expect(try todo(id).reminder == at(spring, 18))
        library.move([id], to: .today(evening: true))
        #expect(try todo(id).reminder == at(today, 18))
    }

    @Test func aTypedTimeIsWrittenOnce() throws {
        let id = try #require(library.addTodo("r", at: .today(evening: false), fields: ["reminder": .string(ISO.string(at(today, 18)))]))
        let tomorrow = today.adding(days: 1, calendar: calendar), before = try library.store.pending().count
        library.setWhen([id], .day(tomorrow), at: TimeOfDay(hour: 9, minute: 0))
        #expect(try todo(id).reminder == at(tomorrow, 9))
        #expect(try library.store.pending().count == before + 1)
    }

    @Test func aReminderGoesWithTheDate() throws {
        let area = try #require(library.addArea("Home"))
        let changes: [(UUID) -> Void] = [{ self.library.setWhen([$0], .someday) }, { self.library.setWhen([$0], .anytime) },
                                         { self.library.setWhen([$0], nil) }, { self.library.move([$0], to: .someday) },
                                         { self.library.move([$0], to: .anytime) }, { self.library.move([$0], to: .inbox) }]
        for change in changes {
            let id = try #require(library.addTodo("r", at: .today(evening: false), fields: ["reminder": .string(ISO.string(at(today, 18)))]))
            library.move([id], to: .area(area))
            #expect(try todo(id).reminder == at(today, 18), "a new list keeps the date, so the reminder too")
            change(id)
            #expect(try todo(id).reminder == nil)
        }
    }

    @Test func aRepeatsNextReminderComesFromItsRule() throws {
        let rule = try #require(RepeatRule.parse("every day at 9am"))
        let id = try #require(library.addTodo("pills", at: .today(evening: false),
                                              fields: ["repeat": rule.value, "reminder": .string(ISO.string(at(today, 9)))]))
        library.setWhen([id], .day(today.adding(days: 2, calendar: calendar)))
        #expect(try todo(id).reminder == at(today.adding(days: 2, calendar: calendar), 9))
        library.complete(id)
        let next = try #require(library.snapshot.todos.first { $0.isOpen })
        #expect(next.reminder == at(today.adding(days: 3, calendar: calendar), 9))
    }
}
