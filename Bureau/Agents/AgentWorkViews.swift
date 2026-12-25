import BureauKit
import SwiftUI

extension Todo {
    var isAsking: Bool { if case .asking = work { true } else { false } }
    /// The agent that made it is named apart from the one working on it, unless they're the same.
    var showsMaker: Bool { agentName != nil && (work == nil || worker != agentName) }
}

extension AgentWork {
    /// On the agent's badge.
    func label(_ agent: String) -> String {
        switch self {
        case .given: "Given to \(agent)"
        case .working, .answered: agent
        case .asking: "\(agent) asks"
        case .done: "\(agent) finished"
        }
    }

    /// After the badge.
    var detail: String? {
        switch self {
        case .working(let line): line
        case .answered: "You answered"
        case .given, .asking, .done: nil
        }
    }
}

/// How it's going with the agent that has the open to-do: where it has got to, what it asks with a field to answer in,
/// or what it made.
struct AgentPanel: View {
    static let replyID = "reply"

    let todo: Todo
    @Bindable var card: CardEditor
    let model: ScreenModel
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var textSize

    var body: some View {
        if let worker = todo.worker, let work = todo.work {
            let agent = AgentStyle.name(worker)
            VStack(alignment: .leading, spacing: 10) {
                let isBig = textSize.isAccessibilitySize, layout = isBig ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) : AnyLayout(HStackLayout(spacing: 8))
                layout {
                    if !isBig { AgentAvatar(name: agent, size: 20).accessibilityHidden(true) }
                    Text(heading(work, agent)).fontWeight(.semibold).foregroundStyle(AgentStyle.text(agent))
                    if !isBig { Spacer(minLength: 0) }
                    if case .done = work, let at = todo.completedAt { Text(DayText.edited(at, today: library.today, calendar: library.calendar)).foregroundStyle(Palette.muted) }
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
                content(work, agent)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(AgentStyle.tint(agent)))
            .padding(.top, 10)
            .sensoryFeedback(.success, trigger: work) { _, new in if case .answered = new { true } else { false } }
        }
    }

    private func heading(_ work: AgentWork, _ agent: String) -> String {
        switch work {
        case .given: "Given to \(agent)"
        case .working: "\(agent) is working on it"
        case .asking: "\(agent) asks"
        case .answered: "You answered \(agent)"
        case .done: "\(agent) finished this"
        }
    }

    @ViewBuilder private func content(_ work: AgentWork, _ agent: String) -> some View {
        switch work {
        case .given: note("It starts when it next checks in.")
        case .working(let line): Text(line).font(.callout).foregroundStyle(Palette.ink)
        case .asking(let question):
            Text(question).font(.body).foregroundStyle(Palette.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            field("Reply…", label: "Reply to \(agent)")
        case .answered(let reply):
            if card.isReplying { field("Reply…", label: "Reply to \(agent)") } else {
                Text(reply).font(.body).foregroundStyle(Palette.ink).fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: 10, lineSpacing: 8) {
                    note("It goes on when it next checks in.")
                    Button("Change") { card.startReply(reply) }.font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textButton)
                        .buttonStyle(.plain).contentShape(Rectangle().inset(by: -12))
                }
            }
        case .done(let id):
            if let made = library.snapshot.note(id) {
                Button { model.openNote(made.id) } label: {
                    HStack(spacing: 10) {
                        Glyph("note.text", size: 20).foregroundStyle(Palette.note)
                        Text(made.displayTitle).font(.callout.weight(.medium)).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.muted).accessibilityHidden(true)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 44)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Palette.trayRow))
                    .contentShape(Rectangle())
                }
                .buttonStyle(ChipStyle())
                .accessibilityHint("Opens what \(agent) made")
            } else if id != nil {
                note("The note it made was deleted, or isn’t on \(thisDevice).")
            }
            if card.isReplying { field("What’s still to do?", label: "What’s still to do", mayBeEmpty: true) } else {
                Button { card.startReply() } label: { ChipLabel(text: "Send Back…", symbol: "arrow.uturn.backward") }.buttonStyle(ChipStyle())
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Palette.muted).fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ placeholder: String, label: String, mayBeEmpty: Bool = false) -> some View {
        let isBlank = card.reply.allSatisfy(\.isWhitespace), sends = mayBeEmpty || !isBlank
        return HStack(alignment: .bottom, spacing: 6) {
            TextBox(text: $card.reply, placeholder: placeholder, label: label, style: .picker,
                    isFocused: card.focus == .reply, movesOn: card.focus != nil, focusChanged: { card.fieldFocused(.reply, $0) },
                    onReturn: { if sends { model.sendReply() } }, returnKey: .send, keys: [.escape, .commandEnter],
                    onKey: { if $0 == .commandEnter { if sends { model.sendReply() } } else { model.close() } })
                .padding(.vertical, 9)
            Button { model.sendReply() } label: {
                Image(systemName: "arrow.up").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(sends ? Palette.blue : Palette.checkBorder))
                    .contentShape(Circle().inset(by: -8))
            }
            .buttonStyle(ChipStyle())
            .disabled(!sends)
            .animation(EditMotion.chip, value: sends)
            .accessibilityLabel(mayBeEmpty ? "Send Back" : "Send")
            .padding(.bottom, 5)
        }
        .padding(.leading, 14).padding(.trailing, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
            shape.fill(Palette.trayRow).overlay { shape.strokeBorder(Palette.rim, lineWidth: 0.5) }
        }
        .contentShape(Rectangle())
        .onTapGesture { card.focus = .reply }
        .id(Self.replyID)
        .transition(.opacity)
    }
}

/// The note an agent made for a to-do, on its row: one tap away.
struct ResultChip: View {
    let note: Note
    let open: () -> Void

    var body: some View {
        Button(action: open) { ChipLabel(text: note.displayTitle, symbol: "note.text", tint: Palette.note) }.buttonStyle(ChipStyle())
    }
}

/// Who works on the open to-do, among the card's other chips.
struct GiveChip: View {
    let todo: Todo
    let model: ScreenModel

    var body: some View {
        let agents = model.agentNames
        if todo.isOpen, todo.assignee != nil || !agents.isEmpty {
            Menu {
                GiveItems(ids: [todo.id], agents: agents, model: model)
                if todo.assignee != nil { TakeBackButton(ids: [todo.id], model: model) }
            } label: { ChipLabel(text: todo.assignee.map(AgentStyle.name) ?? "Give to", symbol: "sparkles", tint: todo.assignee.map { AgentStyle.text(AgentStyle.name($0)) } ?? Palette.ink) }
                .buttonStyle(ChipStyle())
                .landing(todo.assignee)
                .accessibilityLabel("Give to")
                .accessibilityValue(todo.assignee.map(AgentStyle.name) ?? "None")
                .transition(EditMotion.arrival)
        }
    }
}

/// What a to-do's long-press menu has for agents.
struct AgentMenuItems: View {
    let ids: [UUID]
    let model: ScreenModel

    var body: some View {
        let todos = ids.compactMap(model.library.snapshot.todo), open = todos.filter(\.isOpen), agents = model.agentNames
        let one = todos.count == 1 ? todos[0] : nil
        if !open.isEmpty && !agents.isEmpty || open.contains(where: { $0.assignee != nil }) || one?.work != nil {
            Divider()
            if let one, one.isAsking { Button("Answer…", systemImage: "arrowshape.turn.up.left") { model.open(one.id) } }
            if let one, case .done(let result) = one.work {
                if let note = model.library.snapshot.note(result) { Button("Open “\(note.displayTitle)”", systemImage: "note.text") { model.openNote(note.id) } }
                Button("Send Back…", systemImage: "arrow.uturn.backward") { model.startSendingBack(one.id) }
            }
            if !open.isEmpty, !agents.isEmpty { Menu("Give to", systemImage: "sparkles") { GiveItems(ids: open.map(\.id), agents: agents, model: model) } }
            if open.contains(where: { $0.assignee != nil }) { TakeBackButton(ids: open.map(\.id), model: model) }
        }
    }
}

private struct GiveItems: View {
    let ids: [UUID]
    let agents: [String]
    let model: ScreenModel
    @Environment(AppModel.self) private var app: AppModel?

    var body: some View {
        let given = Set(ids.map { model.library.snapshot.todo($0)?.assignee })
        ForEach(agents, id: \.self) { agent in
            Toggle(AgentStyle.name(agent), isOn: Binding(get: { given == [agent] }, set: { _ in
                model.give(ids, to: agent)
                // It may ask something while Bureau isn't open.
                if let app { Task { await AgentNotices.allow(app) } }
            }))
        }
    }
}

private struct TakeBackButton: View {
    let ids: [UUID]
    let model: ScreenModel

    var body: some View { Button("Take Back", systemImage: "arrow.uturn.backward") { model.give(ids, to: nil) } }
}

/// What agents finished today, at the end of Today: a to-do they check off leaves its list at once, and what they made
/// for it is what I'm waiting for. The rest are in the Logbook.
struct FinishedByAgents: View {
    let todos: [Todo]
    let model: ScreenModel

    var body: some View {
        HStack(spacing: 8) {
            Glyph("checkmark", size: 17).foregroundStyle(Palette.logbook)
            Text("Finished by Agents").font(.body.bold()).foregroundStyle(Palette.ink)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10).padding(.top, 22).padding(.bottom, 6)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
        ForEach(todos) { todo in FinishedRow(todo: todo, model: model).transition(.opacity) }
    }
}

private struct FinishedRow: View {
    let todo: Todo
    let model: ScreenModel
    @Environment(Library.self) private var library

    var body: some View {
        let note: Note? = if case .done(let id) = todo.work { library.snapshot.note(id) } else { nil }
        Button { if let note { model.openNote(note.id) } else { model.reveal(todo.id) } } label: {
            HStack(alignment: .top, spacing: 14) {
                TodoCheckbox(state: todo.state, size: 23) {}.frame(width: 23, height: 23).allowsHitTesting(false).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(todo.title.isEmpty ? "New To-Do" : todo.title).foregroundStyle(Palette.ink).multilineTextAlignment(.leading).lineLimit(3)
                    FlowLayout(spacing: 12, lineSpacing: 3, minLineHeight: 19) {
                        if let agent = todo.worker { AgentBadge(name: AgentStyle.name(agent)) }
                        if let note {
                            HStack(spacing: 5) { Glyph("note.text", size: 14).foregroundStyle(Palette.note); Text(note.displayTitle) }
                        }
                        if let at = todo.completedAt { Text(DayText.time(at)) }
                    }
                    .type(14).foregroundStyle(Palette.muted).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoteRowStyle())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contextMenu {
            Button("Show in Logbook", systemImage: "checkmark") { model.reveal(todo.id) }
            Button("Send Back…", systemImage: "arrow.uturn.backward") { model.startSendingBack(todo.id) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityActions {
            Button("Show in Logbook") { model.reveal(todo.id) }
            Button("Send Back") { model.startSendingBack(todo.id) }
        }
        .accessibilityHint(note == nil ? "Shows it in the Logbook" : "Opens what it made")
    }
}
