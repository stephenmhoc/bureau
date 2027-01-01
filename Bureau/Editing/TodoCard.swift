import BureauCore
import BureauKit
import SwiftUI

/// A to-do opened where it sits in the list: title, notes, checklist, and what else can be set along the bottom. The
/// text lives in the model's `CardEditor`, which saves it; there's no Save.
struct TodoCard: View {
    let todo: Todo
    let model: ScreenModel

    var body: some View {
        if let card = model.card, card.id == todo.id { OpenCard(todo: todo, card: card, model: model) }
    }
}

private struct OpenCard: View {
    let todo: Todo
    @Bindable var card: CardEditor
    let model: ScreenModel

    var body: some View {
        CardFrame {
            CardHead(state: todo.state) { model.toggleDone(todo.id) } title: {
                TextBox(text: $card.title, placeholder: "New To-Do", label: "Title", style: .title,
                        isFocused: card.focus == .title, movesOn: card.focus != nil, focusChanged: { card.fieldFocused(.title, $0) },
                        onReturn: { model.close() }, keys: [.escape, .tab, .commandEnter], onKey: key)
            }
            if TodoMaker.isShown(todo) || todo.needsYou && !todo.isAsking { attribution }
            if todo.work != nil { AgentPanel(todo: todo, card: card, model: model).transition(EditMotion.arrival) }
            TextBox(text: $card.notes, placeholder: "Notes", label: "Notes", style: .notes,
                    isFocused: card.focus == .notes, movesOn: card.focus != nil, focusChanged: { card.fieldFocused(.notes, $0) },
                    keys: [.escape, .backTab, .commandEnter], onKey: key)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .padding(.leading, CardMetrics.indent)
            if !card.checklist.isEmpty {
                ChecklistEditor(card: card).padding(.leading, CardMetrics.indent)
            }
            CardChips(todo: todo, card: card, model: model).padding(.top, 12)
        }
        .animation(EditMotion.rows, value: todo.work)
        .background { KeepsInView(isActive: card.focus != nil).accessibilityHidden(true) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { model.close() }
        .editorSource(nil, model)
    }

    private func key(_ key: EditKey) {
        switch key {
        case .tab: card.focus = .notes
        case .backTab: card.focus = .title
        default: model.close()
        }
    }

    private var attribution: some View {
        FlowLayout(spacing: 12, lineSpacing: 3) {
            if todo.needsYou, !todo.isAsking { Text("Needs you").fontWeight(.semibold).foregroundStyle(Palette.needsYou) }
            TodoMaker(todo: todo)
        }
        .font(.footnote)
        .padding(.top, 2)
        .padding(.leading, CardMetrics.indent)
    }
}

/// A card's checkbox and title, level on the first line.
struct CardHead<Title: View>: View {
    let state: TodoState
    /// nil for a to-do that can't be completed yet.
    let toggle: (() -> Void)?
    @ViewBuilder let title: Title
    @ScaledMetric(relativeTo: .body) private var line: CGFloat = 22

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            TodoCheckbox(state: state, size: 23, action: toggle ?? {}).frame(height: line)
                .allowsHitTesting(toggle != nil).accessibilityHidden(toggle == nil)
            title
        }
    }
}

/// What's set on the open to-do, and what can be, in the order of the design. They run off the card's edge and scroll;
/// at the largest text sizes they wrap instead.
private struct CardChips: View {
    let todo: Todo
    let card: CardEditor
    let model: ScreenModel
    @Environment(Library.self) private var library
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            FlowLayout(spacing: 8, lineSpacing: 8) { chips }.padding(.leading, CardMetrics.indent)
        } else {
            ScrollViewReader { scroller in
                // Tall enough for the chips' 44pt to count, without taking more room.
                ScrollView(.horizontal) { HStack(spacing: 8) { chips }.padding(.vertical, 6) }
                    // A chip near the edge that takes a longer value comes fully into view, once it has its new width.
                    .onChange(of: model.editor) { was, now in
                        guard now == nil, let was, was.todos == [todo.id] else { return }
                        Task { withAnimation(EditMotion.chip) { scroller.scrollTo(was.kind) } }
                    }
            }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                .contentMargins(.leading, CardMetrics.indent + CardMetrics.inset, for: .scrollContent)
                .contentMargins(.trailing, CardMetrics.inset, for: .scrollContent)
                .padding(.horizontal, -CardMetrics.inset)
                .padding(.vertical, -6)
        }
    }

    @ViewBuilder private var chips: some View {
        let s = library.snapshot, today = library.today, cal = library.calendar
        let request = EditorRequest(kind: .when, todos: [todo.id])
        let when = model.when(of: todo)
        let look = WhenLook(when, today: today)

        chip(.when, value: when.map { DayText.when($0, today: today, calendar: cal) }, name: "When", look.symbol, look.tint) {
            model.choose(when: nil, for: request)
        }
        if todo.isOpen {
            Button { model.setFocus([todo.id], !todo.focus) } label: {
                ChipLabel(text: "Focus", symbol: "target", tint: Palette.focus, isOn: todo.focus)
            }
            .buttonStyle(ChipStyle())
            .modifier(Switched(isOn: todo.focus))
            .accessibilityRepresentation { Toggle("Focus", isOn: Binding { todo.focus } set: { model.setFocus([todo.id], $0) }) }
        }
        chip(.tags, value: todo.tags.isEmpty ? nil : todo.tags.joined(separator: ", "), name: "Tags", "tag") {
            model.setTags(todo.id, [])
        }
        // Near enough to the front to be seen without scrolling.
        GiveChip(todo: todo, model: model)
        let due = todo.deadline.map { $0 <= today } ?? false
        chip(.deadline, value: todo.deadline.map { DayText.when($0, today: today, calendar: cal) }, name: "Deadline", "flag.fill",
             due ? Palette.due : Palette.ink) {
            model.choose(deadline: nil, for: request)
        }
        let project = s.project(s.projectID(of: todo)), area = s.area(todo.area)
        chip(.move, value: project?.title ?? area?.title, name: "Move",
             project != nil ? "circle" : area.map { areaSymbol($0.title) } ?? "arrow.right", project != nil ? Palette.blue : Palette.ink,
             link: (project.map { .project($0.id) } ?? area.map { .area($0.id) }).flatMap { $0 == model.session.list ? nil : $0 }, clear: nil)
        if card.checklist.isEmpty {
            Button { card.addItem() } label: { ChipLabel(text: "Checklist", symbol: "list.bullet", tint: Palette.ink) }
                .buttonStyle(ChipStyle())
                .accessibilityLabel("Add Checklist")
                .transition(EditMotion.arrival)
        }
        ForEach(s.linkedNotes(of: todo.ref)) { note in
            Button { model.openNote(note.id) } label: { ChipLabel(text: note.displayTitle, symbol: "note.text", tint: Palette.note) }
                .buttonStyle(ChipStyle())
                .accessibilityLabel("Note, \(note.displayTitle)")
                .contextMenu { Button("Remove Link", systemImage: "xmark") { library.unlink(todo.ref, note.ref, undo: model.undo) } }
                .transition(EditMotion.arrival)
        }
        chip(.repeatRule, value: todo.isRepeating ? todo.repeatRule.flatMap { RepeatRule($0) }?.summary ?? "Repeats" : nil, name: "Repeat", "repeat") {
            model.choose(rule: nil, for: request)
        }
    }

    private func chip(_ kind: EditorRequest.Kind, value: String?, name: String, _ symbol: String, _ tint: Color = Palette.ink,
                      link: ListID? = nil, clear: (() -> Void)?) -> some View {
        Button { model.edit(kind, [todo.id]) } label: { ChipLabel(text: value ?? name, symbol: symbol, tint: tint) }
            .buttonStyle(ChipStyle())
            .landing(value)
            .editorSource(kind, model)
            .id(kind)
            .contextMenu {
                if let link, let value { Button("Show “\(value)”", systemImage: "arrow.right") { model.go(to: link) } }
                if value != nil, let clear { Button("Clear", systemImage: "xmark", action: clear) }
            }
            .accessibilityLabel(name)
            .accessibilityValue(value ?? "None")
            .accessibilityActions {
                if let link, let value { Button("Show \(value)") { model.go(to: link) } }
                if value != nil, let clear { Button("Clear", action: clear) }
            }
    }
}

/// A date's icon and colour, wherever one is shown.
struct WhenLook {
    var symbol = "calendar"
    var tint = Palette.ink

    init(_ when: ParsedWhen?, today: Day) {
        switch when?.when {
        case .day(let d) where d <= today: (symbol, tint) = when!.evening ? ("moon.fill", Palette.evening) : ("star.fill", Palette.star)
        case .day: tint = Palette.upcoming
        case nil: break
        }
    }
}

/// The design's pill: a 14pt icon and 15pt text.
struct ChipLabel: View {
    let text: String
    let symbol: String
    var tint: Color = Palette.ink
    /// Filled with its colour: something that's on.
    var isOn = false
    @ScaledMetric(relativeTo: .subheadline) private var line: CGFloat = 22

    var body: some View {
        HStack(spacing: 6) {
            Glyph(symbol, size: 14).foregroundStyle(isOn ? Palette.pane : tint)
                .id(symbol)
                .transition(EditMotion.arrival)
            Text(text).font(.subheadline).foregroundStyle(isOn ? Palette.pane : Palette.ink).lineLimit(1)
                .contentTransition(.numericText())
        }
        .frame(minHeight: line)
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(isOn ? tint : Palette.pill))
        // On or off in the very next frame. Faded, its words went the colour of what's behind them halfway, and it looked slow.
        .animation(nil, value: isOn)
    }
}

struct ChipStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle().inset(by: -6))
            .scaleEffect(configuration.isPressed ? 0.94 : 1)
            .opacity(configuration.isPressed ? 0.75 : 1)
            .animation(EditMotion.chip, value: configuration.isPressed)
    }
}

/// A chip that's on or off: it swells as it's switched, as a checkbox does, with a tap. Never smaller first, which reads as waiting.
private struct Switched: ViewModifier {
    let isOn: Bool

    func body(content: Content) -> some View {
        content
            .keyframeAnimator(initialValue: 1.0, trigger: isOn) { view, scale in view.scaleEffect(scale) } keyframes: { _ in
                CubicKeyframe(UIAccessibility.isReduceMotionEnabled ? 1 : 1.07, duration: Motion.Pop.swell)
                CubicKeyframe(1, duration: Motion.Pop.settle)
            }
            .sensoryFeedback(.impact(flexibility: .soft), trigger: isOn)
    }
}

private struct Landing: ViewModifier {
    let value: String?

    func body(content: Content) -> some View {
        content
            .animation(EditMotion.chip, value: value)
            .keyframeAnimator(initialValue: 1.0, trigger: value) { view, scale in view.scaleEffect(scale) } keyframes: { _ in
                let pop = !UIAccessibility.isReduceMotionEnabled
                CubicKeyframe(pop ? 0.94 : 1, duration: 0.08)
                CubicKeyframe(pop ? 1.08 : 1, duration: 0.12)
                SpringKeyframe(1, duration: 0.28, spring: .bouncy)
            }
            .sensoryFeedback(.impact(flexibility: .soft), trigger: value)
    }
}

extension View {
    /// A value landing in a chip: it changes in place with a small bounce and a tap.
    func landing(_ value: String?) -> some View { modifier(Landing(value: value)) }
}

/// The mockup's sizes, in points.
enum CardMetrics {
    /// The card's padding.
    static let inset: CGFloat = 16
    /// Where text starts, after the checkbox and its gap.
    static let indent: CGFloat = 37
}

/// The room inside an open or new to-do's card. The list draws the card itself (`CardSurface`), so it can grow out of
/// the row.
struct CardFrame<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(CardMetrics.inset)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
