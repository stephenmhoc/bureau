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

    /// nil: a mix of its own, which stays as it is until a step is chosen.
    var step: AgentAccess? { AgentAccess(permissions) }

    mutating func choose(_ step: AgentAccess) { permissions = step.permissions(journal: readsJournal) }

    /// It takes both the permission and, with only some lists, a scope that has the journal.
    var readsJournal: Bool {
        get { permissions.contains(.readJournal) && (choice.everything || choice.journal) }
        set {
            if newValue { permissions.insert(.readJournal) } else { permissions.remove(.readJournal) }
            // One that writes the journal still has to reach it.
            choice.journal = newValue || permissions.contains(.writeJournal)
        }
    }

    /// Choosing "only some lists" starts from all of them, to leave some out, rather than from none.
    mutating func seesEverything(_ all: Bool, in s: LibrarySnapshot) {
        guard all != choice.everything else { return }
        let journal = readsJournal
        choice.everything = all
        if !all, choice.areas.isEmpty, choice.projects.isEmpty, !choice.unfiled {
            choice.areas = Set(s.areas.map(\.id))
            choice.projects = Set(s.projects.filter { $0.isOpen && $0.area == nil }.map(\.id))
            choice.unfiled = true
        }
        readsJournal = journal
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
