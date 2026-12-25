import BureauCore
import BureauKit
import Foundation

/// Giving to-dos to agents and getting them back, from the menus and the open card.
extension WindowModel {
    private var targetTodos: [Todo] { targets.compactMap(library.snapshot.todo) }

    /// The open ones among the targets, which are those that can be given.
    var givableTodos: [Todo] { list == .trash ? [] : targetTodos.filter(\.isOpen) }
    var canTakeBack: Bool { givableTodos.contains { $0.assignee != nil } }

    /// - Parameter agent: nil takes them back.
    func give(to agent: String?) {
        let ids = commandTargets().filter { library.snapshot.todo($0)?.isOpen ?? false }
        guard !ids.isEmpty else { return }
        groupUndo(agent.map { "Give to \(AgentStyle.name($0))" } ?? "Take Back") {
            session.perform { for id in ids {
                // What I had begun to say was for another.
                if library.snapshot.todo(id)?.worker != agent { agentWords[id] = nil }
                library.give(id, to: agent, undo: undo)
            } }
        }
        // It may ask something.
        if agent != nil, let app { Task { await AgentNotices.allow(app) } }
    }

    /// The one finished to-do an agent did, for Open Result and Send Back.
    var finishedTodo: Todo? {
        guard list != .trash, targets.count == 1, let t = targetTodos.first, case .done = t.work else { return nil }
        return t
    }

    func answer(_ id: UUID) {
        guard let words = agentWords[id], !words.allSatisfy(\.isWhitespace) else { return }
        flushEdits()
        session.perform { library.answer(id, words, undo: undo) }
        // Kept if it couldn't be saved.
        if case .answered = library.snapshot.todo(id)?.work { agentWords[id] = nil }
    }

    /// Opens the to-do's card with room to say what's still to do.
    func beginSendingBack(_ id: UUID) {
        if expanded != id { open(id) }
        if expanded == id { sendingBack = id }
    }

    func sendBack(_ id: UUID) {
        guard case .done = library.snapshot.todo(id)?.work else { return }
        collapse()
        let words = agentWords[id] ?? ""
        Self.animated { session.perform { library.sendBack(id, words, undo: undo) } }
        if library.snapshot.todo(id)?.isOpen == true { agentWords[id] = nil }
    }

    func openResult(of todo: Todo) {
        if let id = todo.resultNote(in: library.snapshot)?.id { openNoteOverList(id) }
    }
}

extension Todo {
    /// The note an agent handed over with it, unless it's gone.
    func resultNote(in s: LibrarySnapshot) -> Note? { s.note(result) }
}

/// What the screen says about a to-do an agent has.
enum AgentWords {
    /// After the agent's initial: "Claude Code is working".
    static func label(_ todo: Todo, _ work: AgentWork, _ worker: String) -> String {
        let name = AgentStyle.name(worker)
        return switch work {
        case .given: "Given to \(name)"
        case .working: "\(name) is working"
        case .asking: "\(name) asks"
        case .answered: todo.question == nil ? "Sent back to \(name)" : "You answered \(name)"
        // Done by me, with what an agent had handed over.
        case .done: todo.completedBy?.isAgent == false ? name : "\(name) finished"
        }
    }

    /// Its own words, or mine to it.
    static func line(_ work: AgentWork) -> String? {
        switch work {
        case .working(let words), .asking(let words), .answered(let words): words.replacingOccurrences(of: "\n", with: " ")
        case .given, .done: nil
        }
    }
}
