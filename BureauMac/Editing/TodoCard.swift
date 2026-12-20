import BureauCore
import BureauKit
import SwiftUI

enum CardField: Hashable {
    case title, notes, checklist(UUID)
}

/// A to-do opened in place, Things' signature: title, notes, checklist and tags, with When, Deadline, Repeat and Move
/// along the bottom. Text is saved when a field loses focus and when the card closes, so each edit is one undo step.
struct TodoCard: View {
    let todo: Todo
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager
    @State private var title = ""
    @State private var notes = ""
    @State private var checklist: [ChecklistItem] = []
    @State private var loaded = false
    @FocusState private var focus: CardField?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TodoCheckbox(state: todo.state) { library.toggleDone(todo.id, undo: undoManager) }
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                TextField("New To-Do", text: $title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .medium))
                    .focused($focus, equals: .title)
                    .onSubmit { commitTitle(); model.collapse() }
                    .onChange(of: title) { _, t in
                        // Return, if the field took it as a new line: the title is one line, so close the card.
                        if t.contains(where: \.isNewline) {
                            title = t.filter { !$0.isNewline }
                            commitTitle()
                            model.collapse()
                        }
                    }
            }
            GrowingTextEditor(text: $notes, placeholder: "Notes")
                .focused($focus, equals: .notes)
                .padding(.leading, 21)

            if !checklist.isEmpty {
                ChecklistEditor(items: $checklist, focus: $focus, commit: commitChecklist)
                    .padding(.leading, 25)
                    .padding(.top, 2)
            }

            CardFooter(todo: todo, model: model,
                       addChecklistItem: addChecklistItem)
                .padding(.leading, 25)
                .padding(.top, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        }
        .background(ViewProbe { [model] in model.cardView = WeakView($0) })
        .onAppear {
            load()
            focus = .title
            // Focusing selects the whole title; Things puts the cursor at its end instead.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
                NSApp.sendAction(#selector(NSResponder.moveToEndOfDocument(_:)), to: nil, from: nil)
            }
        }
        .onDisappear(perform: commitAll)
        .onChange(of: focus) { old, _ in
            switch old {
            case .title: commitTitle()
            case .notes: commitNotes()
            case .checklist: commitChecklist()
            case nil: break
            }
        }
        .onChange(of: todo) { if focus == nil { load() } }
        .onChange(of: model.cardRequest) { _, request in
            guard let request, model.expanded == todo.id else { return }
            switch request.kind {
            case .checklist: addChecklistItem()
            case .tags: model.popover = EditorPopover(kind: .tags, anchor: todo.id)
            }
        }
    }

    private func load() {
        title = todo.title
        notes = todo.notes
        checklist = todo.checklist
        loaded = true
    }

    private func addChecklistItem() {
        let item = ChecklistItem(title: "")
        checklist.append(item)
        Task { focus = .checklist(item.id) }
    }

    private func commitAll() {
        commitTitle()
        commitNotes()
        commitChecklist()
    }

    private func commitTitle() {
        guard loaded, let current = library.snapshot.todo(todo.id) else { return }
        let t = title.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if t.isEmpty { title = current.title; return }
        if t != current.title { library.rename(todo.ref, t, undo: undoManager) }
    }

    private func commitNotes() {
        guard loaded, let current = library.snapshot.todo(todo.id), notes != current.notes else { return }
        library.set(todo.ref, ["notes": notes.isEmpty ? nil : .string(notes)], undo: undoManager, action: "Change Notes")
    }

    private func commitChecklist() {
        guard loaded, let current = library.snapshot.todo(todo.id) else { return }
        let kept = checklist.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty || focus == .checklist($0.id) }
        let saved = kept.filter { !$0.title.trimmingCharacters(in: .whitespaces).isEmpty }
        if saved != current.checklist { library.setChecklist(todo.id, saved, undo: undoManager) }
        if kept != checklist { checklist = kept }
    }
}

/// The chips and buttons along a card's bottom: what's set on the left (each with a clear button), and the buttons
/// to set the rest on the right, as in Things.
private struct CardFooter: View {
    let todo: Todo
    let model: WindowModel
    let addChecklistItem: () -> Void
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        let today = library.today
        let cal = library.calendar
        HStack(spacing: 6) {
            if let w = todo.when {
                chip(w == today ? (todo.evening ? "This Evening" : "Today") : DayText.when(w, evening: todo.evening, today: today, calendar: cal),
                     symbol: w <= today ? (todo.evening ? "moon.fill" : "star.fill") : "calendar",
                     tint: w <= today ? (todo.evening ? .indigo : .yellow) : .red, kind: .when) {
                    library.setWhen([todo.id], nil, undo: undoManager)
                }
            } else if todo.isSomeday {
                chip("Someday", symbol: "archivebox.fill", tint: .brown, kind: .when) { library.setWhen([todo.id], nil, undo: undoManager) }
            }
            if let d = todo.deadline {
                chip("Deadline: " + DayText.when(d, today: today, calendar: cal), symbol: "flag.fill",
                     tint: d <= today ? .red : .secondary, kind: .deadline) {
                    library.setDeadline(todo.id, nil, undo: undoManager)
                }
            }
            if let raw = todo.repeatRule, let rule = RepeatRule(raw) {
                chip(rule.summary, symbol: "repeat", tint: .secondary, kind: .repeatRule) {
                    library.set(todo.ref, ["repeat": nil], undo: undoManager, action: "Don’t Repeat")
                }
            }
            ForEach(todo.tags, id: \.self) { tag in
                Button {
                    library.setTags(todo.id, todo.tags.filter { $0 != tag }, undo: undoManager)
                } label: {
                    TagChip(tag: tag)
                }
                .buttonStyle(.plain)
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .help("Remove “\(tag)”")
            }
            Spacer(minLength: 8)
            iconButton("tag", help: "Tags (⇧⌘T)", kind: .tags)
            Button { addChecklistItem() } label: { Image(systemName: "checklist") }
                .help("Checklist (⇧⌘C)")
            iconButton("flag", help: "Deadline (⇧⌘D)", kind: .deadline, hidden: todo.deadline != nil)
            iconButton("repeat", help: "Repeat (⇧⌘R)", kind: .repeatRule, hidden: todo.isRepeating)
            iconButton("calendar", help: "When (⌘S)", kind: .when, hidden: todo.when != nil || todo.isSomeday)
            iconButton("arrow.right", help: "Move (⇧⌘M)", kind: .move)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .font(.system(size: 12))
    }

    /// Read in `body`, so Observation redraws the footer when the popover changes.
    private func binding(_ kind: EditorPopover.Kind) -> Binding<Bool> {
        let shown = model.popover == EditorPopover(kind: kind, anchor: todo.id) && model.expanded == todo.id
        return Binding(get: { shown }, set: { [model] in if !$0, model.popover?.kind == kind { model.popover = nil } })
    }

    @ViewBuilder
    private func iconButton(_ symbol: String, help: String, kind: EditorPopover.Kind, hidden: Bool = false) -> some View {
        if !hidden {
            Button { model.popover = EditorPopover(kind: kind, anchor: todo.id) } label: { Image(systemName: symbol) }
                .help(help)
                .popover(isPresented: binding(kind), arrowEdge: .bottom) { EditorPopoverContent(kind: kind, model: model) }
        }
    }

    private func chip(_ text: String, symbol: String, tint: Color, kind: EditorPopover.Kind, clear: @escaping () -> Void) -> some View {
        HStack(spacing: 4) {
            Button { model.popover = EditorPopover(kind: kind, anchor: todo.id) } label: {
                Label { Text(text).foregroundStyle(.primary) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
                    .labelStyle(.tightIcon)
            }
            Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                .help("Clear")
        }
        .font(.system(size: 11.5, weight: .medium))
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quinary))
        .popover(isPresented: binding(kind), arrowEdge: .bottom) { EditorPopoverContent(kind: kind, model: model) }
    }
}

/// A checklist: small circles, Return adds the next item, Delete on an empty item removes it, drag to reorder.
struct ChecklistEditor: View {
    @Binding var items: [ChecklistItem]
    var focus: FocusState<CardField?>.Binding
    let commit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach($items) { $item in
                HStack(spacing: 8) {
                    Button {
                        item.done.toggle()
                        commit()
                    } label: {
                        Image(systemName: item.done ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(item.done ? Color.accentColor : .secondary)
                            .font(.system(size: 12))
                    }
                    .buttonStyle(.plain)
                    TextField("", text: $item.title)
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(item.done ? .secondary : .primary)
                        .focused(focus, equals: .checklist(item.id))
                        .onSubmit { insert(after: item.id) }
                        .onKeyPress(.delete) {
                            guard item.title.isEmpty else { return .ignored }
                            remove(item.id)
                            return .handled
                        }
                        .onChange(of: item.title) { _, text in split(item.id, text) }
                }
                .padding(.vertical, 4)
                .overlay(alignment: .bottom) { Rectangle().fill(.separator.opacity(0.5)).frame(height: 0.5).padding(.leading, 20) }
                .draggable(ChecklistDrag(id: item.id)) {
                    Text(item.title).padding(6).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
                }
                .dropDestination(for: ChecklistDrag.self) { drags, _ in
                    guard let moving = drags.first?.id, moving != item.id,
                          let from = items.firstIndex(where: { $0.id == moving }) else { return false }
                    let m = items.remove(at: from)
                    let to = items.firstIndex(where: { $0.id == item.id }) ?? items.count
                    items.insert(m, at: to)
                    commit()
                    return true
                }
            }
        }
    }

    private func insert(after id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        if items[i].title.trimmingCharacters(in: .whitespaces).isEmpty {
            focus.wrappedValue = nil
            return
        }
        let new = ChecklistItem(title: "")
        items.insert(new, at: i + 1)
        commit()
        Task { focus.wrappedValue = .checklist(new.id) }
    }

    private func remove(_ id: UUID) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        items.remove(at: i)
        if i > 0 { focus.wrappedValue = .checklist(items[i - 1].id) } else { focus.wrappedValue = .notes }
        commit()
    }

    /// Several pasted lines become several items.
    private func split(_ id: UUID, _ text: String) {
        guard text.contains(where: \.isNewline), let i = items.firstIndex(where: { $0.id == id }) else { return }
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard let first = lines.first else { items[i].title = ""; return }
        items[i].title = first
        items.insert(contentsOf: lines.dropFirst().map { ChecklistItem(title: $0) }, at: i + 1)
        commit()
    }
}

nonisolated struct ChecklistDrag: Codable, Transferable {
    var id: UUID
    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .bureauTodos)
    }
}

/// A new to-do being typed. It isn't saved until it has a title; Return or clicking away saves it.
struct DraftCard: View {
    let model: WindowModel
    @FocusState private var focus: CardField?

    var body: some View {
        let title = Binding(get: { model.draft?.title ?? "" }, set: { model.draftTitleChanged($0) })
        let notes = Binding(get: { model.draft?.notes ?? "" }, set: { model.draft?.notes = $0 })
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TodoCheckbox(state: .open) {}
                    .disabled(true)
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                TextField("New To-Do", text: title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .medium))
                    .focused($focus, equals: .title)
                    .onSubmit {
                        model.commitDraft()
                        model.listFocusRequest += 1
                    }
            }
            GrowingTextEditor(text: notes, placeholder: "Notes")
                .focused($focus, equals: .notes)
                .padding(.leading, 21)
            HStack(spacing: 6) {
                if let label = placementLabel {
                    Label(label.text, systemImage: label.symbol)
                        .labelStyle(.tightIcon)
                        .font(.system(size: 11.5, weight: .medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(.quinary))
                }
                Spacer()
                button("tag", .tags)
                button("checklist", nil)
                button("flag", .deadline)
                button("repeat", .repeatRule)
                button("calendar", .when)
                button("arrow.right", .move)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .font(.system(size: 12))
            .padding(.leading, 25)
            .padding(.top, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        }
        .background(ViewProbe { [model] in model.cardView = WeakView($0) })
        .onAppear { focus = .title }
    }

    /// The draft's buttons save it first, then act on the new to-do's card.
    private func button(_ symbol: String, _ kind: EditorPopover.Kind?) -> some View {
        Button {
            guard let id = model.commitDraft(keepOpen: true) else { return }
            if let kind { model.popover = EditorPopover(kind: kind, anchor: id) } else { model.cardRequest = .init(kind: .checklist) }
        } label: { Image(systemName: symbol) }
        .disabled((model.draft?.title ?? "").trimmingCharacters(in: .whitespaces).isEmpty)
    }

    private var placementLabel: (text: String, symbol: String)? {
        guard let d = model.draft else { return nil }
        switch d.placement {
        case .today(let evening): return evening ? ("This Evening", "moon.fill") : ("Today", "star.fill")
        case .someday: return ("Someday", "archivebox")
        case .day(let day): return (DayText.when(day, today: model.library.today, calendar: model.library.calendar), "calendar")
        default: return nil
        }
    }
}

/// A plain multi-line editor that grows with its text, for notes. Return makes a new line.
struct GrowingTextEditor: View {
    @Binding var text: String
    let placeholder: String

    var body: some View {
        // The hidden text sizes the editor, so it grows a line at a time.
        Text(text + " ")
            .font(.system(size: 13))
            .padding(.leading, 5)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .opacity(0)
            .overlay(alignment: .topLeading) {
                TextEditor(text: $text)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .scrollContentBackground(.hidden)
                    .scrollDisabled(true)
                    .scrollIndicators(.never)
            }
            .overlay(alignment: .topLeading) {
                if text.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                }
            }
    }
}
