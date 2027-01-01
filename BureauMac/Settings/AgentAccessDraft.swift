import BureauCore
import BureauKit
import Foundation

/// What an agent may do and see, as Settings shows and changes it.
struct AgentAccessDraft {
    private(set) var permissions: Set<Permission>
    /// Remembers which lists, while it's all of them.
    private(set) var choice: ScopeChoice

    init(_ access: AgentAccess) { (permissions, choice) = (access.permissions, ScopeChoice(access.scope)) }
    init(_ agent: AgentInfo) { self.init(AgentAccess(agent.permissions, agent.scope)) }

    var access: AgentAccess { AgentAccess(permissions, choice.scope) }

    mutating func set(_ what: AgentMay, _ on: Bool) { change { $0.set(what, on) } }

    mutating func edit(_ body: (inout AgentAccess) -> Void) { change(body) }

    mutating func choose(_ new: ScopeChoice) {
        let had = access
        choice = new
        var now = had
        now.choose(new.scope)
        (permissions, choice.journal) = (now.permissions, now.may(.journal))
    }

    /// Choosing "only some lists" starts from all of them, to leave some out, rather than from none.
    mutating func seesEverything(_ all: Bool, in s: LibrarySnapshot) {
        guard all != choice.everything else { return }
        var new = choice
        new.everything = all
        if !all, new.areas.isEmpty, new.projects.isEmpty, !new.unfiled {
            new.areas = Set(s.areas.map(\.id))
            new.projects = Set(s.projects.filter { $0.isOpen && $0.area == nil }.map(\.id))
            new.unfiled = true
        }
        choose(new)
    }

    func matches(_ agent: AgentInfo) -> Bool { access == AgentAccess(agent.permissions, agent.scope) }

    private mutating func change(_ body: (inout AgentAccess) -> Void) {
        var new = access
        body(&new)
        (permissions, choice.journal) = (new.permissions, new.may(.journal))
    }
}

extension ScopeChoice {
    init(_ scope: Scope) {
        self.init(everything: scope.everything, areas: scope.areas, projects: scope.projects, journal: scope.journal, unfiled: scope.unfiled)
    }
}
