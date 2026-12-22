import BureauKit
import SwiftUI

/// A new to-do being typed, where it will go. Dates, #lists, @tags and !deadlines are understood as they're typed.
struct DraftCard: View {
    static let scrollID = "draft"
    let model: ScreenModel

    var body: some View {
        if let draft = model.draft { NewCard(draft: draft, model: model).id(ObjectIdentifier(draft)) }
    }
}

private struct NewCard: View {
    @Bindable var draft: TodoDraft
    let model: ScreenModel
    @State private var bar = CaptureBar.Host()
    @Environment(Library.self) private var library

    var body: some View {
        let reading = draft.reading(in: library)
        let bar = bar.view(draft, model)
        CardFrame {
            CardHead(state: .open, toggle: nil) {
                TextBox(text: $draft.title, placeholder: "New To-Do", label: "Title", style: .newTitle,
                        isFocused: draft.focus == .title, movesOn: draft.focus != nil, focusChanged: { draft.fieldFocused(.title, $0) },
                        highlights: reading.phrases.map(\.range), accessory: bar,
                        onReturn: { model.close(confirmed: true) }, keys: [.escape, .tab, .commandEnter], onKey: key)
            }
            notes(model.destinationText(draft, reading), reading, bar)
                .padding(.top, 8)
                .padding(.leading, CardMetrics.indent)
            if !draft.checklist.isEmpty {
                ChecklistEditor(card: draft, accessory: bar)
                    .padding(.top, 10)
                    .padding(.leading, CardMetrics.indent)
            }
            picked(reading)
            if draft.isAsFilled, !draft.isEmpty {
                Button("Add To-Do") { model.close(confirmed: true) }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).font(.subheadline.weight(.semibold))
                    .padding(.top, 12).padding(.leading, CardMetrics.indent)
            }
        }
        .background { KeepsInView(isActive: draft.focus != nil).accessibilityHidden(true) }
        .accessibilityElement(children: .contain)
        .accessibilityAction(.escape) { model.close() }
        .editorSource(nil, model)
        .animation(EditMotion.chip, value: reading.phrases)
        .sensoryFeedback(.selection, trigger: reading.phrases.count) { $1 > $0 }
    }

    private func key(_ key: EditKey) {
        switch key {
        case .tab: draft.focus = .notes
        case .backTab: draft.focus = .title
        case .commandEnter: model.close(confirmed: true)
        default: model.close()
        }
    }

    /// Notes, with where the to-do will go in the same place until there are some.
    @ViewBuilder private func notes(_ place: String?, _ reading: TodoDraft.Reading, _ bar: UIView) -> some View {
        let hint = place ?? (reading.phrases.isEmpty ? nil : understood(reading))
        let sharesLine = hint != nil && draft.notes.isEmpty && draft.focus != .notes
        ZStack(alignment: .topLeading) {
            TextBox(text: $draft.notes, placeholder: sharesLine ? "" : "Notes", label: "Notes", style: .notes,
                    isFocused: draft.focus == .notes, movesOn: draft.focus != nil, focusChanged: { draft.fieldFocused(.notes, $0) },
                    accessory: bar, keys: [.escape, .backTab, .commandEnter], onKey: key)
            if sharesLine, let hint { hintLine(hint, reading) }
        }
        if !sharesLine, let hint { hintLine(hint, reading).padding(.top, 4) }
    }

    private func hintLine(_ text: String, _ reading: TodoDraft.Reading) -> some View {
        HStack(spacing: 6) {
            Text(text).font(.callout).foregroundStyle(Palette.muted)
                .contentTransition(.numericText())
                .allowsHitTesting(false)
            if let last = reading.phrases.last {
                Button { withAnimation(EditMotion.chip) { draft.keepAsText(last) } } label: {
                    Image(systemName: "xmark.circle.fill").font(.footnote).foregroundStyle(Palette.metaIcon.opacity(0.7))
                        .frame(width: 28, height: 22)
                        .contentShape(Rectangle().inset(by: -11))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep “\(last.text)” as text")
            }
        }
        .frame(minHeight: 22)
        .transition(.opacity)
    }

    /// What was recognised, when it doesn't change where the to-do goes.
    private func understood(_ r: TodoDraft.Reading) -> String {
        func has(_ k: QuickEntry.Kind) -> Bool { r.phrases.contains { $0.kind == k } }
        var parts: [String] = []
        if has(.when), let w = r.when { parts.append(DayText.when(w, today: library.today, calendar: library.calendar)) }
        if has(.deadline), let d = r.deadline { parts.append("Due " + DayText.when(d, today: library.today, calendar: library.calendar)) }
        if has(.tag) { parts.append("Tagged " + r.tags.joined(separator: ", ")) }
        return parts.isEmpty ? "Stays in this list" : parts.joined(separator: ", ")
    }

    /// What was chosen in the bar's pickers, as the open card shows it.
    @ViewBuilder private func picked(_ r: TodoDraft.Reading) -> some View {
        let today = library.today, cal = library.calendar
        let typed = Set(r.phrases.map(\.kind))
        let when = !typed.contains(.when) && r.when != draft.startingWhen ? r.when : nil
        let deadline = typed.contains(.deadline) ? nil : r.deadline
        if when != nil || deadline != nil || !draft.tags.isEmpty || draft.rule != nil {
            FlowLayout(spacing: 8, lineSpacing: 8) {
                if let when {
                    let look = WhenLook(when, today: today)
                    chip(.when, "When", DayText.when(when, today: today, calendar: cal), look.symbol, look.tint)
                }
                if !draft.tags.isEmpty { chip(.tags, "Tags", draft.tags.joined(separator: ", "), "tag") }
                if let deadline { chip(.deadline, "Deadline", DayText.when(deadline, today: today, calendar: cal), "flag.fill") }
                if let rule = draft.rule { chip(.repeatRule, "Repeat", rule.summary, "repeat") }
            }
            .padding(.top, 12)
            .padding(.leading, CardMetrics.indent)
            .transition(EditMotion.arrival)
        }
    }

    private func chip(_ kind: EditorRequest.Kind, _ name: String, _ value: String, _ symbol: String, _ tint: Color = Palette.ink) -> some View {
        Button { model.edit(kind) } label: { ChipLabel(text: value, symbol: symbol, tint: tint) }
            .buttonStyle(ChipStyle())
            .landing(value)
            .editorSource(kind, model)
            .onDisappear { model.cardFrames[kind] = nil }
            .transition(EditMotion.arrival)
            .accessibilityLabel(name)
            .accessibilityValue(value)
    }
}

/// When, Move, Tags, Deadline and Checklist over the keyboard, for a to-do that doesn't exist yet: the mockup's .acc.
struct CaptureBar: View {
    let draft: TodoDraft
    let model: ScreenModel

    var body: some View {
        // Lit for what was picked here; the title shows what was typed.
        HStack(spacing: 0) {
            button("When", "calendar", isSet: draft.when != draft.startingWhen) { model.edit(.when) }
            button("Move", "arrow.right", isSet: draft.destination != nil) { model.edit(.move) }
            button("Tags", "tag", isSet: !draft.tags.isEmpty) { model.edit(.tags) }
            button("Deadline", "flag.fill", isSet: draft.deadline != nil) { model.edit(.deadline) }
            button("Checklist", "list.bullet", isSet: !draft.checklist.isEmpty) { draft.addItem() }
        }
        .padding(.horizontal, 6)
        .frame(height: 46)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 24))
        .frame(maxWidth: 480)
        .padding(.horizontal, 14)
        .padding(.bottom, 12)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }

    private func button(_ title: String, _ symbol: String, isSet: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Glyph(symbol, size: 20)
                .foregroundStyle(isSet ? Palette.textButton : Palette.ink)
                .landing(isSet ? "set" : nil)
                .frame(maxWidth: .infinity, minHeight: 46)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(EditMotion.chip, value: isSet)
        .accessibilityLabel(title)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: symbol) }
    }

    /// One bar for all of a card's fields, so it stays put as the cursor moves between them.
    final class Host {
        private var made: UIView?

        func view(_ draft: TodoDraft, _ model: ScreenModel) -> UIView {
            if let made { return made }
            let view = Container(CaptureBar(draft: draft, model: model))
            made = view
            return view
        }
    }

    private final class Container: UIView {
        private let host: UIHostingController<CaptureBar>

        init(_ bar: CaptureBar) {
            host = UIHostingController(rootView: bar)
            super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 58))
            autoresizingMask = .flexibleWidth
            host.view.backgroundColor = .clear
            host.safeAreaRegions = []
            host.view.frame = bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            addSubview(host.view)
        }

        required init?(coder: NSCoder) { fatalError("not used") }
    }
}
