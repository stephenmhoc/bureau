import BureauKit
import Foundation

/// Giving to-dos to agents and getting them back.
extension ScreenModel {
    var agentNames: [String] { AgentRoster.shared.names(in: library.snapshot) }

    /// Gives open to-dos to an agent, or takes them back with nil, as one undo step.
    func give(_ ids: [UUID], to agent: String?) {
        let ids = ids.filter { library.snapshot.todo($0).map { $0.isOpen && $0.assignee != agent } ?? false }
        guard !ids.isEmpty else { return }
        agentStep(agent == nil ? "Take Back" : "Give to \(AgentTitle.of(agent!))") { for id in ids { library.give(id, to: agent, undo: undo) } }
        finished(with: ids)
    }

    /// Sends what's typed in the open card: an answer, or what's still to do with something that came back done.
    func sendReply() {
        guard let card, let todo = library.snapshot.todo(card.id) else { return }
        let text = card.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        if case .done = todo.work {
            agentStep("Send Back") { library.sendBack(todo.id, text, undo: undo) }
        } else {
            guard !text.isEmpty, todo.isOpen else { return }
            agentStep("Answer") { library.answer(todo.id, text, undo: undo) }
        }
        // Where it couldn't be saved, what was typed is still there to send again.
        guard case .answered = library.snapshot.todo(todo.id)?.work else { return }
        card.sentReply()
    }

    /// Opens a to-do an agent finished, ready for what's still to do.
    func startSendingBack(_ id: UUID) {
        if openTodo != id { if content.allTodos.contains(where: { $0.id == id }) { open(id) } else { reveal(id) } }
        guard let card, card.id == id else { return }
        card.startReply()
    }

    private func agentStep(_ name: String, _ body: () -> Void) {
        flushEdits()
        Self.animated { session.perform { undo.step(name, body) } }
    }

    /// What agents finished today that this list no longer shows, latest first.
    var finishedByAgents: [Todo] {
        guard session.list == .today else { return [] }
        let shown = Set(content.allTodos.map(\.id)), start = library.calendar.startOfDay(for: library.now())
        return library.snapshot.todos.filter { t in
            guard case .done = t.work, t.completedBy?.isAgent == true, let at = t.completedAt else { return false }
            return at >= start && !shown.contains(t.id)
        }.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
    }
}
