import BureauCore
import BureauKit
import SwiftUI

extension Priority {
    var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    var color: Color {
        switch self {
        case .high: Palette.due
        case .medium: Palette.star
        case .low: Palette.metaIcon
        }
    }

    fileprivate var marks: String {
        switch self {
        case .high: "!!!"
        case .medium: "!!"
        case .low: "!"
        }
    }
}

/// In front of a to-do's title in every list: that it's in Focus, and how much it matters.
struct TodoMarks: View {
    let todo: Todo

    var body: some View {
        if todo.isOpen {
            // As text, so it sits on the title's line.
            if todo.focus { Text(Image(systemName: "target")).fontWeight(.bold).foregroundStyle(Palette.focus).fixedSize().accessibilityLabel("Focus") }
            if let priority = todo.priority {
                Text(priority.marks).fontWeight(.heavy).foregroundStyle(priority.color).fixedSize().accessibilityLabel("\(priority.title) priority")
            }
        }
    }
}

/// None, low, medium or high, for a menu, with a tick by the one these to-dos have.
struct PriorityItems: View {
    let todos: [Todo]
    let set: (Priority?) -> Void

    var body: some View {
        ForEach(Priority.allCases.sorted(by: >), id: \.self) { item($0.title, $0) }
        Divider()
        item("None", nil)
    }

    private func item(_ title: String, _ priority: Priority?) -> some View {
        Toggle(title, isOn: Binding { !todos.isEmpty && todos.allSatisfy { $0.priority == priority } } set: { _ in set(priority) })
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
