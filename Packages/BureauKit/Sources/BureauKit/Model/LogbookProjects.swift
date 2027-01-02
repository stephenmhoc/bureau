import BureauCore
import Foundation

/// Projects shown as rows inside the dated lists, as Things does: the Logbook lists finished projects on the day they
/// were finished, and Upcoming lists scheduled projects on the day they start.
public struct DatedProjects: Sendable, Equatable {
    /// The list's sections, with a section added for each day or month that has only projects.
    public var content: ListContent
    /// The projects to show at the top of each section.
    public var projects: [ListSection.Kind: [Project]]

    public init(content: ListContent, projects: [ListSection.Kind: [Project]]) {
        self.content = content
        self.projects = projects
    }
}

public extension LibrarySnapshot {
    /// Open projects that start after `today`, in start order.
    func scheduledProjects(today: Day) -> [Project] {
        projects.filter { $0.isOpen && ($0.when.map { $0 > today } ?? false) }
            .sorted { ($0.when!, $0.sortKey, $0.id.uuidString) < ($1.when!, $1.sortKey, $1.id.uuidString) }
    }

    /// Adds Upcoming's scheduled projects to its sections: on their day for the next week, in their month after that.
    func addingScheduledProjects(to content: ListContent, today: Day, calendar: Calendar = .current) -> DatedProjects {
        let scheduled = scheduledProjects(today: today)
        guard !scheduled.isEmpty else { return DatedProjects(content: content, projects: [:]) }
        let horizon = today.adding(days: 7, calendar: calendar)
        var out = content
        var rows: [ListSection.Kind: [Project]] = [:]
        let fmt = DateFormatter()
        fmt.calendar = calendar
        fmt.timeZone = calendar.timeZone
        for p in scheduled {
            let when = p.when!
            let kind: ListSection.Kind
            if when <= horizon {
                kind = .day(when)
            } else {
                let key = "\(when.year)-\(String(format: "%02d", when.month))"
                kind = .later(key)
                if !out.sections.contains(where: { $0.kind == kind }) {
                    fmt.dateFormat = when.year == today.year ? "LLLL" : "LLLL yyyy"
                    out.sections.append(ListSection(kind: kind, title: fmt.string(from: when.date(calendar: calendar)), todos: []))
                }
            }
            rows[kind, default: []].append(p)
        }
        // Months sort by their "yyyy-MM" key, after the week's days.
        let days = out.sections.filter { if case .later = $0.kind { false } else { true } }
        let months = out.sections.filter { if case .later = $0.kind { true } else { false } }
            .sorted { a, b in
                if case .later(let x) = a.kind, case .later(let y) = b.kind { return x < y }
                return false
            }
        out.sections = days + months
        return DatedProjects(content: out, projects: rows)
    }

    /// Adds finished projects to the Logbook's days, given when each was finished.
    func addingFinishedProjects(to content: ListContent, finished: [UUID: Date], calendar: Calendar = .current) -> DatedProjects {
        let done = projects.filter { !$0.isOpen }
        guard !done.isEmpty else { return DatedProjects(content: content, projects: [:]) }
        var out = content
        var rows: [ListSection.Kind: [Project]] = [:]
        for p in done.sorted(by: { (finished[$0.id] ?? .distantPast) > (finished[$1.id] ?? .distantPast) }) {
            let kind = ListSection.Kind.day(Day(finished[p.id] ?? .distantPast, calendar: calendar))
            if !out.sections.contains(where: { $0.kind == kind }) {
                out.sections.append(ListSection(kind: kind, title: nil, todos: []))
            }
            rows[kind, default: []].append(p)
        }
        // Newest day first, as the Logbook's to-dos are, below what agents finished.
        out.sections.sort { a, b in
            if case .day(let x) = a.kind, case .day(let y) = b.kind { return x > y }
            return a.kind == .finishedByAgents && b.kind != .finishedByAgents
        }
        return DatedProjects(content: out, projects: rows)
    }
}

public extension Library {
    /// When each finished project was finished: the time its status last changed.
    func projectFinishTimes() -> [UUID: Date] {
        _ = snapshot
        let states = (try? store.records(.project, includeDeleted: false)) ?? []
        var out: [UUID: Date] = [:]
        for s in states where s.fields["status"]?.string.map({ $0 != "open" }) ?? false {
            if let clock = s.clocks["status"] { out[s.ref.id] = Date(timeIntervalSince1970: Double(clock.millis) / 1000) }
        }
        return out
    }

    /// A list's sections with the projects Things shows among them: finished ones in the Logbook, scheduled ones in
    /// Upcoming. Other lists come back as they are.
    func addingDatedProjects(to content: ListContent, of id: ListID) -> DatedProjects {
        switch id {
        case .upcoming: snapshot.addingScheduledProjects(to: content, today: today, calendar: calendar)
        case .logbook: snapshot.addingFinishedProjects(to: content, finished: projectFinishTimes(), calendar: calendar)
        default: DatedProjects(content: content, projects: [:])
        }
    }
}
