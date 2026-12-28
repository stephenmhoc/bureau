import BureauCore
import BureauKit
import Foundation

/// What an agent may do and see, as Settings shows and changes it.
struct AgentAccessDraft {
    private(set) var permissions: Set<Permission>
    var choice: ScopeChoice

    /// As the server has it, or what a new one starts with.
    init(_ agent: AgentInfo?, kind: AgentKind) {
        if let agent {
            permissions = Set(agent.permissions)
            choice = ScopeChoice(agent.scope)
        } else {
            permissions = (kind == .claudeCode ? AgentAccess.work : .help).permissions(journal: false)
            choice = ScopeChoice()
        }
    }

    /// As chosen before, for one with no key yet.
    init(_ kept: AgentDrafts.Draft) { (permissions, choice) = (kept.permissions, ScopeChoice(kept.scope)) }

    var kept: AgentDrafts.Draft { .init(permissions: permissions, scope: choice.scope) }

    /// nil: a mix of its own, which stays as it is until a step is chosen.
    var step: AgentAccess? { AgentAccess(permissions) }

    mutating func choose(_ step: AgentAccess) {
        if !choice.everything, !choice.journal { permissions.subtract(AgentAccess.journal) }
        permissions = step.permissions(keepingJournalOf: permissions)
    }

    /// It takes both the permission and, with only some lists, a scope that has the journal.
    var readsJournal: Bool {
        get { may(.readJournal) }
        set { setJournal(.readJournal, newValue) }
    }

    /// Adding entries of its own, and changing those. Never anyone else's.
    var writesJournal: Bool {
        get { may(.writeJournal) }
        set { setJournal(.writeJournal, newValue) }
    }

    private func may(_ p: Permission) -> Bool { permissions.contains(p) && (choice.everything || choice.journal) }

    private mutating func setJournal(_ p: Permission, _ on: Bool) {
        // Out of its reach until now, the other mustn't come on with this one.
        if !choice.everything, !choice.journal { permissions.subtract(AgentAccess.journal) }
        if on { permissions.insert(p) } else { permissions.remove(p) }
        choice.journal = !permissions.isDisjoint(with: AgentAccess.journal)
    }

    /// Choosing "only some lists" starts from all of them, to leave some out, rather than from none.
    mutating func seesEverything(_ all: Bool, in s: LibrarySnapshot) {
        guard all != choice.everything else { return }
        let (reads, writes) = (readsJournal, writesJournal)
        choice.everything = all
        if !all, choice.areas.isEmpty, choice.projects.isEmpty, !choice.unfiled {
            choice.areas = Set(s.areas.map(\.id))
            choice.projects = Set(s.projects.filter { $0.isOpen && $0.area == nil }.map(\.id))
            choice.unfiled = true
        }
        choice.journal = true
        (readsJournal, writesJournal) = (reads, writes)
    }

    func matches(_ agent: AgentInfo) -> Bool { permissions == Set(agent.permissions) && choice.scope == agent.scope }

    /// What a mix of its own allows, in words.
    var mix: String {
        let words = Permission.allCases.filter(permissions.contains).map(\.words)
        return words.isEmpty ? "Nothing at all." : words.formatted(.list(type: .and)).capitalizedFirst + "."
    }
}

extension ScopeChoice {
    init(_ scope: Scope) {
        self.init(everything: scope.everything, areas: scope.areas, projects: scope.projects, journal: scope.journal, unfiled: scope.unfiled)
    }
}

private extension Permission {
    var words: String {
        switch self {
        case .readTodos: "read to-dos"
        case .readNotes: "read notes"
        case .readJournal: "read the journal"
        case .suggestTodos: "suggest to-dos"
        case .flagNeedsYou: "ask you things"
        case .completeTodos: "complete its to-dos"
        case .writeNotes: "write notes"
        case .editMyNotes: "edit your notes"
        case .writeJournal: "write the journal"
        case .publish: "publish"
        case .addTodos: "add to-dos and projects"
        case .tidyLists: "date, tag and file your to-dos"
        }
    }
}

enum AgentName {
    /// What the server takes for a name, from what was typed: "My Codex" → "my-codex".
    static func make(_ typed: String) -> String {
        let plain = typed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        let words = plain.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return String(words.joined(separator: "-").prefix(40)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }
}
