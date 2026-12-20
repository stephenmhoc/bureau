import BureauCore
import Foundation

/// One area's projects in All Projects, or the projects in no area (`area` nil).
public struct ProjectGroup: Sendable, Equatable, Identifiable {
    /// nil for the projects in no area.
    public var area: Area?
    /// Open projects that are active now: anytime, or started already.
    public var active: [Project]
    /// Open projects scheduled for later or set aside for Someday, behind "Show N later projects".
    public var later: [Project]
    /// Completed and canceled projects, behind "Show logged projects".
    public var logged: [Project]

    public var id: UUID? { area?.id }

    public init(area: Area?, active: [Project], later: [Project], logged: [Project]) {
        self.area = area
        self.active = active
        self.later = later
        self.logged = logged
    }
}

public extension LibrarySnapshot {
    /// All Projects, as Things shows it: each area in sidebar order with its projects, then the projects in no area.
    /// An area with no projects at all is left out. A project whose area is gone counts as in no area.
    func projectGroups(today: Day) -> [ProjectGroup] {
        func group(_ area: Area?) -> ProjectGroup? {
            let mine = projects.filter { (self.area($0.area)?.id) == area?.id }
            guard !mine.isEmpty else { return nil }
            let open = mine.filter(\.isOpen)
            let isLater = { (p: Project) in p.isSomeday || (p.when.map { $0 > today } ?? false) }
            return ProjectGroup(area: area, active: open.filter { !isLater($0) }, later: open.filter(isLater),
                                logged: mine.filter { !$0.isOpen })
        }
        return areas.compactMap(group) + [group(nil)].compactMap { $0 }
    }
}

public extension Library {
    /// All Projects' groups as of today.
    func projectGroups() -> [ProjectGroup] { snapshot.projectGroups(today: today) }
}
