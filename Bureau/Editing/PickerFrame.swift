import SwiftUI

/// What every picker shares: a title, a field to type in, the choices, and keys that work whether or not the field has
/// the cursor. As tall as its choices need, and never shorter while it's open, so it doesn't jump as I type.
struct PickerFrame<Content: View>: View {
    let title: String
    let prompt: String
    var symbol = "magnifyingglass"
    @Binding var query: String
    let inPopover: Bool
    /// Long lists open at half height, to pull up.
    var isLong = false
    /// The choice the arrow keys are on, kept in view.
    var highlighted: AnyHashable?
    /// Left and right move among days unless there's text to move through.
    var usesSideKeys = false
    /// Shown in place of the close button, for pickers that stay open.
    var done: String?
    let onKey: (EditKey) -> Void
    @ViewBuilder let content: Content

    @Environment(\.dismiss) private var dismiss
    @State private var typing = false
    @State private var head: CGFloat = 0
    @State private var tallest: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                HStack {
                    Text(title).font(.headline).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if let done {
                        Button(done) { dismiss() }.fontWeight(.semibold).frame(minWidth: 44, minHeight: 44)
                    } else if !inPopover {
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.muted)
                                .frame(width: 30, height: 30).background(Circle().fill(Palette.pill))
                                .frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Close")
                    }
                }
                .frame(minHeight: 44)
                field
            }
            .padding(.horizontal, 16)
            .padding(.top, inPopover ? 6 : 14)
            .padding(.bottom, 8)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { head = $0 }
            ScrollViewReader { scroller in
                ScrollView {
                    content
                        .padding(.horizontal, 8)
                        .padding(.bottom, 12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { tallest = max(tallest, $0) }
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: highlighted) { _, id in if let id { withAnimation(EditMotion.rows) { scroller.scrollTo(id) } } }
            }
            // A popover is as tall as this asks for if there's room beside what it points at, and scrolls if not.
            .frame(minHeight: 0, idealHeight: inPopover ? min(tallest, isLong ? 420 : 600) : nil,
                   maxHeight: inPopover ? min(tallest, isLong ? 420 : 600) : .infinity)
        }
        .frame(width: inPopover ? 344 : nil)
        .background { KeyCatcher(isActive: !typing, onKey: key) { query += $0; typing = true }.accessibilityHidden(true) }
        .presentationDetents(isLong ? [.medium, .large] : [.height(max(head + tallest, 200)), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.pane)
        .accessibilityAction(.escape) { dismiss() }
    }

    private var field: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol).font(.subheadline).foregroundStyle(Palette.muted).frame(height: 22)
            TextBox(text: $query, placeholder: prompt, label: prompt, style: .picker, isFocused: typing, focusChanged: { typing = $0 },
                    onReturn: { key(.enter) },
                    keys: usesSideKeys && query.isEmpty ? [.up, .down, .left, .right, .escape] : [.up, .down, .escape], onKey: key)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Palette.metaIcon).frame(width: 24, height: 22)
                        .contentShape(Rectangle().inset(by: -11))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Text")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.pill))
        .contentShape(Rectangle())
        .onTapGesture { typing = true }
    }

    private func key(_ key: EditKey) {
        if key == .escape { dismiss() } else { onKey(key) }
    }
}

/// A full-width choice: icon, title, and an optional detail or tick.
struct PickerRow: View {
    let title: String
    let symbol: String
    var tint: Color = Palette.metaIcon
    var detail: String?
    var isOn = false
    var isHighlighted = false
    let action: () -> Void
    @ScaledMetric(relativeTo: .body) private var icon: CGFloat = 26

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: icon)
                    .contentTransition(.symbolEffect(.replace))
                Text(title).foregroundStyle(Palette.ink).multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Palette.muted) }
                if isOn { Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(Palette.blue).transition(EditMotion.arrival) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(PickerRowStyle(isHighlighted: isHighlighted))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct PickerRowStyle: ButtonStyle {
    let isHighlighted: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(isHighlighted || configuration.isPressed ? Palette.highlight : .clear))
    }
}

/// A line that says why there are no choices.
struct PickerNote: View {
    let text: String

    var body: some View {
        Text(text).font(.subheadline).foregroundStyle(Palette.muted).padding(.horizontal, 10).padding(.vertical, 12)
    }
}

extension Int? {
    /// The next choice up or down, from none at all.
    func moved(_ key: EditKey, of count: Int) -> Int? {
        guard count > 0 else { return nil }
        guard key == .up || key == .down else { return self }
        guard let self else { return key == .up ? count - 1 : 0 }
        return Swift.min(Swift.max(self + (key == .up ? -1 : 1), 0), count - 1)
    }
}
