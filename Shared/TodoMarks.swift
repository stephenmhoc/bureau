import BureauCore
import BureauKit
import SwiftUI

/// In front of a to-do's title in every list but Today, whose Focus section says it: that it's in Focus.
struct TodoMarks: View {
    let todo: Todo

    var body: some View {
        if todo.isOpen {
            // As text, so it sits on the title's line.
            if todo.focus { Text(Image(systemName: "target")).fontWeight(.bold).foregroundStyle(Palette.focus).fixedSize().accessibilityLabel("Focus") }
        }
    }
}

/// Who made a to-do and who finished it, when that wasn't me. Only on the open to-do: in a list it would be in the way.
struct TodoMaker: View {
    let todo: Todo

    var body: some View {
        if let agent = todo.agentName.map(AgentStyle.name) { AgentBadge(name: agent, label: "Added by \(agent)") }
        // One it was given says so with what came of it.
        if todo.isDone, todo.worker == nil, let agent = todo.completedBy?.agentName.map(AgentStyle.name) { AgentBadge(name: agent, label: "Completed by \(agent)") }
    }

    static func isShown(_ todo: Todo) -> Bool { todo.agentName != nil || todo.isDone && todo.worker == nil && todo.completedBy?.agentName != nil }
}
