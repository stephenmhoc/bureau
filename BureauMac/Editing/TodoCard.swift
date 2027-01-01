import BureauCore
import BureauKit
import SwiftUI

enum CardField: Hashable {
    case title, notes, checklist(UUID)
}

/// A to-do opened in place, Things' signature: title, notes, checklist and tags, with When, Deadline, Repeat and Move
/// along the bottom. `RecordText` holds and saves what's typed; leaving a field makes it one undo step.
struct TodoCard: View {
    let todo: Todo
    @Bindable var text: RecordText
    let model: WindowModel
    @Environment(Library.self) private var library
    @State private var caret = CaretPlacer()
    @FocusState private var focus: CardField?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            card
            parentLink
        }
        // The link under the card too, or a click on it would close the card before reaching it.
        .background(ViewProbe { [model] in model.cardView = WeakView($0) })
        .onAppear {
            // What's typed goes to the agent then, not over the title.
            guard model.sendingBack != todo.id else { return }
            // Focusing a field selects all its text; Things puts the cursor at the end of the title instead.
            caret.placeAtEnd(whenTextFocusesIn: model.window)
            focus = .title
        }
        .onChange(of: focus) { old, new in
            switch old {
            case .title: text.finish([.title])
            case .notes: text.finish([.notes])
            case .checklist:
                text.dropBlankItems(except: { if case .checklist(let id) = new { id } else { nil } }())
                text.finish([.checklist])
            case nil: break
            }
        }
        .onChange(of: todo) { text.follow() }
        .onChange(of: model.focusingItem, initial: true) { _, id in
            guard let id, text.shown.checklist.contains(where: { $0.id == id }) else { return }
            model.focusingItem = nil
            Task { focus = .checklist(id) }
        }
    }

    /// Under the card, the project or area it's in ("Blog ›"), which goes there, as in Things. Not shown in that list.
    @ViewBuilder private var parentLink: some View {
        let s = library.snapshot
        let parent: (ListID, String)? = {
            if let p = s.project(s.projectID(of: todo)) { return (.project(p.id), p.title) }
            if let a = s.area(todo.area) { return (.area(a.id), a.title) }
            return nil
        }()
        if let (list, title) = parent, list != model.list {
            Button { model.go(to: list) } label: {
                HStack(spacing: 2) {
                    Text(title.isEmpty ? "Untitled" : title)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                }
            }
            .buttonStyle(.plain)
            .font(.system(size: 11.5, weight: .medium))
            .foregroundStyle(Palette.muted)
            .padding(.leading, 14)
            .help("Show \(title)")
        }
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                TodoCheckbox(state: todo.state) { model.toggleDone(todo.id) }
                    .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 3 }
                TextField("New To-Do", text: $text.shown.title, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15, weight: .medium))
                    .focused($focus, equals: .title)
                    .onSubmit { model.collapse() }
                    .onChange(of: text.shown.title) { old, t in
                        guard t.contains(where: \.isNewline) else { return }
                        // Return, if the field took it as a new line, closes the card. Pasted lines become one.
                        let isReturn = t.filter { !$0.isNewline } == old
                        text.shown.title = isReturn ? old : RecordText.oneLine(t)
                        if isReturn { model.collapse() }
                    }
            }
            GrowingTextEditor(text: $text.shown.notes, placeholder: "Notes")
                .focused($focus, equals: .notes)
                .padding(.leading, 21)

            if !text.shown.checklist.isEmpty {
                ChecklistEditor(items: $text.shown.checklist, focus: $focus) { text.finish([.checklist]) }
                    .padding(.leading, 25)
                    .padding(.top, 2)
            }

            if TodoMaker.isShown(todo) { HStack(spacing: 8) { TodoMaker(todo: todo) }.font(.system(size: 11)).padding(.leading, 25) }

            LinkedNotes(todo: todo, model: model)
                .padding(.leading, 25)

            if model.list != .trash { AgentWorkSection(todo: todo, model: model).padding(.leading, 25) }

            CardFooter(todo: todo, model: model)
                .padding(.leading, 25)
                .padding(.top, 4)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Palette.card)
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        }
    }
}

/// Puts the cursor at the end of the next text that takes focus in a window, rather than selecting all of it as AppKit
/// does: it watches the window's first responder and acts on the text view the moment it gets there.
@MainActor
final class CaretPlacer {
    private var observation: NSKeyValueObservation?

    func placeAtEnd(whenTextFocusesIn window: NSWindow?) {
        guard let window else { return }
        observation = window.observe(\.firstResponder, options: [.new]) { [weak self] window, _ in
            MainActor.assumeIsolated {
                guard let tv = window.firstResponder as? NSTextView else { return }
                self?.observation = nil
                // The field selects all its text as it finishes taking focus, after this change is announced; the
                // cursor moves as soon as that's done.
                Task { @MainActor in tv.setSelectedRange(NSRange(location: (tv.string as NSString).length, length: 0)) }
            }
        }
    }
}

/// The notes linked to a to-do, as chips that open them.
private struct LinkedNotes: View {
    let todo: Todo
    let model: WindowModel
    @Environment(Library.self) private var library

    var body: some View {
        let notes = library.snapshot.linkedNotes(of: todo.ref)
        if !notes.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 6) {
                    ForEach(notes) { n in
                        HStack(spacing: 4) {
                            Button { model.openNoteOverList(n.id) } label: {
                                Label { Text(n.displayTitle).foregroundStyle(Palette.ink) } icon: { Image(systemName: "note.text") }.labelStyle(.tightIcon(Palette.note))
                            }
                            .help("Open Note")
                            Button { library.unlink(todo.ref, n.ref, undo: model.undo) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                                .help("Remove Link")
                                .accessibilityLabel("Remove Link")
                        }
                        .padding(.leading, 8).padding(.trailing, 5).padding(.vertical, 3)
                        .background(Capsule().fill(.quinary))
                    }
                }
            }
            .scrollIndicators(.never)
            .buttonStyle(.borderless)
            .font(.system(size: 11.5, weight: .medium))
            .lineLimit(1)
        }
    }
}

/// The chips and buttons along a card's bottom: what's set on the left (each with a clear button), and the buttons
/// to set the rest on the right, as in Things.
private struct CardFooter: View {
    let todo: Todo
    let model: WindowModel
    @Environment(Library.self) private var library
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            FlowLayout(spacing: 6, lineSpacing: 5, minLineHeight: 20) { marks; chips }
                .frame(maxWidth: .infinity, alignment: .leading)
            buttons.frame(height: 20)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .font(.system(size: 12))
    }

    /// Whether it's in Focus and how much it matters, always there to change.
    @ViewBuilder private var marks: some View {
        if todo.isOpen, model.list != .trash {
            Button { model.setFocus(!todo.focus) } label: {
                mark("Focus", "target", icon: todo.focus ? Palette.card : Palette.focus, text: todo.focus ? Palette.card : Palette.ink, fill: todo.focus ? AnyShapeStyle(Palette.focus) : AnyShapeStyle(.quinary))
            }
            .buttonStyle(.plain)
            .help(todo.focus ? "Remove from Focus (⇧⌘F)" : "First in Today (⇧⌘F)")
            .accessibilityRepresentation { Toggle("Focus", isOn: Binding { todo.focus } set: { model.setFocus($0) }) }
            Menu { PriorityItems(todos: [todo]) { model.setPriority($0) } } label: {
                mark(todo.priority?.title ?? "Priority", "exclamationmark", icon: todo.priority?.color ?? Palette.metaIcon, text: Palette.ink, fill: AnyShapeStyle(.quinary))
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(.plain).fixedSize()
            .help("Priority")
            .accessibilityLabel("Priority").accessibilityValue(todo.priority?.title ?? "None")
        }
    }

    private func mark(_ text: String, _ symbol: String, icon: Color, text color: Color, fill: AnyShapeStyle) -> some View {
        Label(text, systemImage: symbol).labelStyle(.tightIcon(icon)).foregroundStyle(color)
            .font(.system(size: 11.5, weight: .medium)).fixedSize()
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(fill))
            .contentShape(Capsule())
    }

    @ViewBuilder private var chips: some View {
        let today = library.today, cal = library.calendar
        if let w = todo.when {
            chip(DayText.when(w, evening: todo.evening, reminder: todo.reminder, today: today, calendar: cal),
                 symbol: w <= today ? (todo.evening ? "moon.fill" : "star.fill") : "calendar",
                 tint: w <= today ? (todo.evening ? .indigo : .yellow) : .red, kind: .when) {
                library.setWhen([todo.id], nil, undo: undoManager)
            }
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
            // Its popover is the tag button's, at the right.
            chipLabel(clearHelp: "Remove “\(tag)”") {
                library.setTags(todo.id, todo.tags.filter { $0 != tag }, undo: undoManager)
            } content: {
                Button(tag) { model.popover = EditorPopover(kind: .tags, anchor: todo.id) }
                    .help("Tags (⇧⌘T)")
            }
        }
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            iconButton("tag", help: "Tags (⇧⌘T)", kind: .tags)
            Button { model.addChecklistItem() } label: { Image(systemName: "checklist") }
                .help("Checklist (⇧⌘C)")
                .accessibilityLabel("Add Checklist")
            iconButton("note.text", help: "Link to Note", kind: .linkNote)
            iconButton("flag", help: "Deadline (⇧⌘D)", kind: .deadline, hidden: todo.deadline != nil)
            iconButton("repeat", help: "Repeat (⇧⌘R)", kind: .repeatRule, hidden: todo.isRepeating)
            iconButton("calendar", help: "When (⌘S)", kind: .when, hidden: todo.when != nil)
            iconButton("arrow.right", help: "Move (⇧⌘M)", kind: .move)
            if todo.isOpen, model.list != .trash {
                Menu {
                    Section("Give to") { GiveToItems(todos: [todo], library: library) { model.give(to: $0) } }
                    if todo.assignee != nil { Divider(); Button("Take Back") { model.give(to: nil) } }
                } label: { Image(systemName: "sparkles") }
                    .menuStyle(.button).menuIndicator(.hidden).fixedSize()
                    .help("Give to an Agent")
                    .accessibilityLabel("Give to an Agent")
            }
        }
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
                .accessibilityLabel(help.prefix { $0 != "(" }.trimmingCharacters(in: .whitespaces))
                .popover(isPresented: binding(kind), arrowEdge: .bottom) { EditorPopoverContent(kind: kind, model: model) }
        }
    }

    private func chip(_ text: String, symbol: String, tint: Color, kind: EditorPopover.Kind, clear: @escaping () -> Void) -> some View {
        chipLabel(clearHelp: "Clear", clear: clear) {
            Button { model.popover = EditorPopover(kind: kind, anchor: todo.id) } label: {
                Label { Text(text).foregroundStyle(.primary) } icon: { Image(systemName: symbol).foregroundStyle(tint) }
                    .labelStyle(.tightIcon)
            }
        }
        .popover(isPresented: binding(kind), arrowEdge: .bottom) { EditorPopoverContent(kind: kind, model: model) }
    }

    /// A capsule with its clear button.
    private func chipLabel(clearHelp: String, clear: @escaping () -> Void, @ViewBuilder content: () -> some View) -> some View {
        HStack(spacing: 4) {
            content()
            Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
                .help(clearHelp)
                .accessibilityLabel(clearHelp)
        }
        .font(.system(size: 11.5, weight: .medium))
        .lineLimit(1)
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 3)
        .background(Capsule().fill(.quinary))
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
                    guard let moving = drags.first?.id, let moved = Self.moving(moving, onto: item.id, in: items) else { return false }
                    items = moved
                    commit()
                    return true
                }
            }
        }
    }

    /// The items with one dropped on another, whose place it takes: below it coming from above, so it can go last.
    static func moving(_ id: UUID, onto target: UUID, in items: [ChecklistItem]) -> [ChecklistItem]? {
        guard id != target, let from = items.firstIndex(where: { $0.id == id }),
              let to = items.firstIndex(where: { $0.id == target }) else { return nil }
        var items = items
        items.insert(items.remove(at: from), at: to)
        return items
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
        CodableRepresentation(contentType: .bureauChecklistItem)
    }
}

/// A new to-do being typed. It isn't saved until something is; Return or clicking away saves it.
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
                button("tag", "Tags", .tags)
                button("checklist", "Checklist", nil)
                button("flag", "Deadline", .deadline)
                button("repeat", "Repeat", .repeatRule)
                button("calendar", "When", .when)
                button("arrow.right", "Move", .move)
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
                .fill(Palette.card)
                .shadow(color: .black.opacity(0.12), radius: 8, y: 2)
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.6), lineWidth: 0.5))
        }
        .background(ViewProbe { [model] in model.cardView = WeakView($0) })
        .onAppear { focus = .title }
    }

    /// The draft's buttons save it first, then act on the new to-do's card.
    private func button(_ symbol: String, _ label: String, _ kind: EditorPopover.Kind?) -> some View {
        Button {
            guard let id = model.commitDraft(keepOpen: true) else { return }
            if let kind { model.popover = EditorPopover(kind: kind, anchor: id) } else { model.addChecklistItem() }
        } label: { Image(systemName: symbol) }
        .help(label)
        .accessibilityLabel(label)
        .disabled(!(model.draft?.hasText ?? false))
    }

    private var placementLabel: (text: String, symbol: String)? {
        guard let d = model.draft else { return nil }
        switch d.placement {
        case .today(let evening): return evening ? ("This Evening", "moon.fill") : ("Today", "star.fill")
        case .day(let day): return (DayText.when(day, today: model.library.today, calendar: model.library.calendar), "calendar")
        case .project, .area:
            // In a group of Today, it's for today.
            return model.list == .today ? ("Today", "star.fill") : nil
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
