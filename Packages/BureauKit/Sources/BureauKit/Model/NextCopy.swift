import BureauCore
import BureauEngine
import Foundation

public extension Todo {
    /// How it repeats, or nil when it doesn't or the rule can't be read.
    var rule: RepeatRule? { repeatRule.flatMap { RepeatRule($0) } }
}

/// A repeating to-do's next copy, for the server to make when an agent completes one.
public enum NextCopy {
    /// The id the next copy of a repeating to-do has, whoever makes it.
    public static func id(of t: Todo) -> UUID? { Library.nextCopyID(of: t) }

    /// What `Library.complete` would make, or an error where that isn't sure to be the same: my devices know what day
    /// it is where I am and which day a week begins on, and the server only the first, if I've said.
    /// It stays given to whom the one before was given.
    public static let onServer: NextCopyMaker = { state, zone, now throws(OpError) in
        guard let value = state.fields["repeat"], Schema.checkRepeat(value) == nil, let t = Todo(state), let id = id(of: t) else {
            throw .forbidden("it repeats in a way that only the owner's devices can work out")
        }
        guard let zone else { throw .forbidden("it repeats, and the owner hasn't set their time zone in Settings, so only they can complete it") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let today = Day(now, calendar: calendar)
        // Finished as soon as it's there, each copy would bring the next, without end.
        if let when = t.when, when > today { throw .forbidden("it repeats, and this one isn't until \(when)") }
        func next(weeksBeginOn day: Int) -> Fields? {
            calendar.firstWeekday = day
            return Library.nextRepeat(of: t, copy: id, completedOn: today, calendar: calendar)
        }
        let monday = next(weeksBeginOn: 2)
        guard next(weeksBeginOn: 1) == monday, next(weeksBeginOn: 7) == monday else {
            throw .forbidden("when it's next depends on which day the owner's weeks begin on, so only they can complete it")
        }
        guard var fields = monday else { return nil }
        (fields["title"], fields["state"]) = (.string(t.title), "open")
        for key in ["area", "project", "heading", "assignee"] { fields[key] = state.fields[key].flatMap { $0.isNull ? nil : $0 } }
        return (id, fields)
    }
}
