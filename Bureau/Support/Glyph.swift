import SwiftUI

/// An icon as the mockups draw it, by its SF Symbol name so code and accessibility stay in Apple's terms. One the
/// mockups don't have falls back to the symbol. It grows with the text beside it.
struct Glyph: View {
    let symbol: String
    @ScaledMetric private var size: CGFloat

    init(_ symbol: String, size: CGFloat = 16) {
        self.symbol = symbol
        _size = ScaledMetric(wrappedValue: size)
    }

    private static let drawn: [String: String] = [
        "plus": "plus", "magnifyingglass": "search", "calendar": "cal", "arrow.right": "move", "flag": "flag", "flag.fill": "flag",
        "tag": "tag", "tray": "inbox", "star": "star", "star.fill": "star", "archivebox": "box", "menubar.rectangle": "layers",
        "checkmark": "check", "trash": "trash", "briefcase": "work", "house": "home", "clock": "clock", "moon.fill": "moon",
        "circle": "ring", "sidebar.left": "sidebar", "chevron.left": "back", "ellipsis": "more", "checklist": "list", "list.bullet": "list",
        "note.text": "note", "square.stack": "stack",
    ]

    var body: some View {
        Group {
            if let name = Self.drawn[symbol] {
                Image("glyph.\(name)").resizable()
            } else {
                Image(systemName: symbol).resizable().fontWeight(.medium).padding(size * 0.12)
            }
        }
        .scaledToFit()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    /// A size from the mockups that still follows the reader's text size.
    func type(_ size: CGFloat, _ weight: Font.Weight = .regular) -> some View { modifier(ScaledType(size: size, weight: weight)) }
}

private struct ScaledType: ViewModifier {
    @ScaledMetric private var size: CGFloat
    let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: size)
        self.weight = weight
    }

    func body(content: Content) -> some View { content.font(.system(size: size, weight: weight)) }
}

extension EnvironmentValues {
    /// Inside the journal, whose glass is a violet dark.
    @Entry var isNight = false
}

/// Glass as in the mockups (.g): Apple's, a little whiter, lifted off the page by a soft shadow.
struct MockupGlass<S: Shape>: ViewModifier {
    let shape: S
    var tint: Color?
    @Environment(\.isNight) private var isNight

    func body(content: Content) -> some View {
        content
            .glassEffect(.regular.tint(tint ?? (isNight ? Color(hex: 0x34304E, alpha: 0.66) : Palette.glass)).interactive(), in: shape)
            .shadow(color: .black.opacity(0.14), radius: 9, y: 6)
    }
}

/// A round glass button (.g.c).
struct GlassButton: View {
    let title: String
    let symbol: String
    var size: CGFloat = 46
    let action: () -> Void

    var body: some View {
        Button(action: action) { GlassCircle(symbol: symbol, size: size) }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
    }
}

struct GlassCircle: View {
    let symbol: String
    var size: CGFloat = 46

    var body: some View {
        Glyph(symbol, size: size > 50 ? 26 : 20)
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .foregroundStyle(Palette.ink)
            .frame(width: size, height: size)
            .contentShape(.circle)
            .modifier(MockupGlass(shape: .circle))
    }
}

/// A glass capsule with words (.g).
struct GlassPill<Label: View>: View {
    var padding: CGFloat = 18
    let action: () -> Void
    @ViewBuilder let label: Label

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) { label }
                .font(.body)
                .foregroundStyle(Palette.ink)
                .padding(.horizontal, padding)
                .frame(minHeight: 46)
                .contentShape(.capsule)
                .modifier(MockupGlass(shape: .capsule))
        }
        .buttonStyle(.plain)
    }
}
