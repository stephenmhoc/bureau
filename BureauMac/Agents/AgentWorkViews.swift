import BureauCore
import BureauKit
import SwiftUI

/// The items of a Give To menu: the agents that could do these to-dos, with a check by the one that has them.
struct GiveToItems: View {
    let todos: [Todo]
    let library: Library
    /// nil: choosing the one that has them takes them back.
    let give: (String?) -> Void
    private var roster: AgentRoster { .shared }

    var body: some View {
        ForEach(roster.agents) { agent in
            let sees = agent.sees(todos, in: library.snapshot)
            Toggle(AgentStyle.name(agent.name) + (sees ? "" : " (can’t see this list)"),
                   isOn: Binding(get: { !todos.isEmpty && todos.allSatisfy { $0.assignee == agent.name } }, set: { give($0 ? agent.name : nil) }))
                .disabled(!sees)
        }
        if roster.agents.isEmpty {
            Button("Set Up an Agent…") { SettingsPanes.show(.agents) }
        }
    }
}

/// In an open to-do: who has it, how it's going, what it asks or what it made, and what I can say back.
struct AgentWorkSection: View {
    let todo: Todo
    let model: WindowModel
    @Environment(Library.self) private var library

    var body: some View {
        if let worker = todo.worker, let work = todo.work {
            VStack(alignment: .leading, spacing: 8) {
                switch work {
                case .given:
                    status(worker, work) { takeBack }
                    Text(next(worker, "It starts when it next checks in.")).foregroundStyle(Palette.muted)
                case .working(let words):
                    status(worker, work) { takeBack }
                    Text(verbatim: words).foregroundStyle(Palette.ink).textSelection(.enabled)
                case .asking(let question):
                    status(worker, work) { takeBack }
                    Text(verbatim: question).font(.system(size: 13)).foregroundStyle(Palette.ink).textSelection(.enabled)
                    AgentReplyField(prompt: "Reply", action: "Reply", words: words) { model.answer(todo.id) }
                case .answered(let reply):
                    status(worker, work) { takeBack }
                    if let question = todo.question { Text(verbatim: question).foregroundStyle(Palette.muted).textSelection(.enabled) }
                    Text(verbatim: "“\(reply)”").foregroundStyle(Palette.ink).textSelection(.enabled)
                    Text(next(worker, "It goes on when it next checks in.")).foregroundStyle(Palette.muted)
                case .done:
                    let isSendingBack = model.sendingBack == todo.id
                    status(worker, work) {
                        if !isSendingBack { Button("Send Back…") { model.beginSendingBack(todo.id) } }
                    }
                    if let note = todo.resultNote(in: library.snapshot) {
                        AgentResultButton(note: note) { model.openResult(of: todo) }
                    }
                    if isSendingBack {
                        AgentReplyField(prompt: "What’s still to do?", action: "Send Back", mayBeEmpty: true, words: words, cancel: { model.sendingBack = nil }) { model.sendBack(todo.id) }
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(.system(size: 12))
            .controlSize(.small)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.ink.opacity(0.055)))
            .accessibilityElement(children: .contain)
        }
    }

    /// Kept by the window, so closing the card doesn't lose what I'd begun to say.
    private var words: Binding<String> {
        Binding(get: { model.agentWords[todo.id] ?? "" }, set: { model.agentWords[todo.id] = $0 })
    }

    /// Unless it won't check in at all.
    private func next(_ worker: String, _ words: String) -> String {
        AgentRoster.shared.isAway(worker) ? "\(AgentStyle.name(worker)) is paused, or not set up any more. See Settings › Agents, or take this back." : words
    }

    private func status(_ worker: String, _ work: AgentWork, @ViewBuilder _ actions: () -> some View) -> some View {
        HStack(spacing: 8) {
            AgentBadge(name: worker, label: AgentWords.label(todo, work, worker)).font(.system(size: 11.5)).fixedSize()
            if case .done = work, let at = todo.completedAt { Text(NoteDates.moment(at, library)).foregroundStyle(Palette.muted) }
            Spacer(minLength: 8)
            actions()
        }
        .lineLimit(1)
    }

    @ViewBuilder private var takeBack: some View {
        if todo.assignee != nil { Button("Take Back") { model.give(to: nil) }.help("Do it yourself instead") }
    }
}

/// The note an agent handed over, to open.
private struct AgentResultButton: View {
    let note: Note
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: "note.text").font(.system(size: 13)).foregroundStyle(Palette.note)
                Text(note.displayTitle).font(.system(size: 13, weight: .medium)).foregroundStyle(Palette.ink).lineLimit(1)
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Palette.muted)
            }
            .padding(.horizontal, 10).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.trayRow))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.pill).opacity(hovering ? 0.6 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("Open Note")
    }
}

/// A few words back to an agent. Return sends them; pasted lines stay lines.
private struct AgentReplyField: View {
    let prompt: String, action: String
    var mayBeEmpty = false
    @Binding var words: String
    var cancel: (() -> Void)?
    let send: () -> Void
    @FocusState private var focused: Bool

    private var canSend: Bool { mayBeEmpty || !words.allSatisfy(\.isWhitespace) }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField(prompt, text: $words, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .lineLimit(1...6)
                .onSubmit(submit)
                .onChange(of: words) { old, new in
                    // Return, when the field took it as a new line, which with ⌥ or ⇧ it should be.
                    guard NSApp.currentEvent?.modifierFlags.isDisjoint(with: [.option, .shift]) ?? true, new.count == old.count + 1, new.contains(where: \.isNewline), new.filter({ !$0.isNewline }) == old.filter({ !$0.isNewline }) else { return }
                    words = old
                    submit()
                }
                .padding(.horizontal, 9).padding(.vertical, 5)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Palette.trayRow))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(focused ? Color.accentColor.opacity(0.6) : Palette.rim, lineWidth: focused ? 1.5 : 0.5))
            if let cancel { Button("Cancel", action: cancel).controlSize(.regular) }
            Button(action, action: submit).buttonStyle(.borderedProminent).controlSize(.regular).disabled(!canSend)
        }
        .onAppear { if cancel != nil { focused = true } }
    }

    private func submit() { if canSend { send() } }
}

/// Who made a project, where it's an agent.
struct ProjectMaker: View {
    let project: Project?

    var body: some View {
        if let agent = project?.createdBy.agentName { AgentBadge(name: agent).font(.system(size: 11)).fixedSize().help("Added by \(AgentStyle.name(agent))") }
    }
}
