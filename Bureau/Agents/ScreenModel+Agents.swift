import BureauKit
import Foundation

/// Giving to-dos to agents and getting them back.
extension ScreenModel {
    var agentNames: [String] { AgentRoster.shared.names(in: library.snapshot) }

    /// Gives open to-dos to an agent, or takes them back with nil, as one undo step.
    func give(_ ids: [UUID], to agent: String?) {
        let ids = ids.filter { library.snapshot.todo($0).map { $0.isOpen && $0.assignee != agent } ?? false }
        guard !ids.isEmpty else { return }
        agentStep(agent == nil ? "Take Back" : "Give to \(AgentStyle.name(agent!))") { for id in ids { library.give(id, to: agent, undo: undo) } }
        finished(with: ids)
    }

    /// Sends what's typed in the open card: an answer, or what's still to do with something that came back done.
    func sendReply() {
        guard let card, let todo = library.snapshot.todo(card.id) else { return }
        let text = card.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        let sent: Bool
        if case .done = todo.work {
            sent = agentStep("Send Back") { library.sendBack(todo.id, text, undo: undo) }
        } else {
            guard !text.isEmpty, todo.isOpen else { return }
            sent = agentStep("Answer") { library.answer(todo.id, text, undo: undo) }
        }
        // Where it couldn't be saved, what was typed is still there to send again.
        if sent { card.sentReply() }
    }

    /// Opens a to-do an agent finished, ready for what's still to do.
    func startSendingBack(_ id: UUID) {
        let start = { [self] in if let card, card.id == id { card.startReply() } }
        if openTodo != id, !content.allTodos.contains(where: { $0.id == id }) { return reveal(id, then: start) }
        open(id)
        start()
    }

    /// False if it couldn't be saved.
    @discardableResult
    private func agentStep(_ name: String, _ body: () -> Void) -> Bool {
        flushEdits()
        var failed = false
        Self.animated { failed = session.failed { undo.step(name, body) } }
        return !failed
    }
}
