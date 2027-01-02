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

/// Which agent made a to-do. Who finished it is said with what came of it. Only on the open to-do: in a list it would be in the way.
struct TodoMaker: View {
    let todo: Todo

    var body: some View {
        if let agent = todo.agentName.map(AgentStyle.name) { AgentBadge(name: agent, label: "Added by \(agent)") }
    }

    static func isShown(_ todo: Todo) -> Bool { todo.agentName != nil }
}
