import SwiftUI

/// An icon and title with less room between them than the default, for the meta line.
/// The meta line's icon and text (.meta span.i): an 11pt icon in the meta grey, 4pt from its text.
struct TightIconLabelStyle: LabelStyle {
    var iconColor: Color = Palette.metaIcon
    #if os(macOS)
    static let iconFont = Font.system(size: 10, weight: .medium)
    #else
    static let iconFont = Font.caption2.weight(.medium)
    #endif

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon
                .font(Self.iconFont)
                .foregroundStyle(iconColor)
            configuration.title
        }
    }
}

extension LabelStyle where Self == TightIconLabelStyle {
    static var tightIcon: TightIconLabelStyle { TightIconLabelStyle() }
    static func tightIcon(_ color: Color) -> TightIconLabelStyle { TightIconLabelStyle(iconColor: color) }
}

struct TagChip: View {
    let tag: String

    var body: some View {
        Text(tag)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Palette.pill))
    }
}

/// Who made it (.badge): a pill in the agent's pale tint, its initial in a 14pt circle, and its name.
struct AgentBadge: View {
    let name: String
    /// What it says instead of just the name, such as "Edited by Claude Code".
    var label: String?
    #if os(macOS)
    private static let gap: CGFloat = 4, avatar: CGFloat = 14, trailing: CGFloat = 7
    #else
    private static let gap: CGFloat = 5, avatar: CGFloat = 16, trailing: CGFloat = 9
    #endif

    var body: some View {
        HStack(spacing: Self.gap) {
            AgentAvatar(name: name, size: Self.avatar).accessibilityHidden(true)
            Text(label ?? AgentStyle.name(name)).fontWeight(.semibold).foregroundStyle(AgentStyle.text(name))
        }
        .padding(.leading, 3)
        .padding(.trailing, Self.trailing)
        .padding(.vertical, 1)
        .background(Capsule().fill(AgentStyle.tint(name)))
    }
}

struct AgentAvatar: View {
    let name: String
    var size: CGFloat = 14

    var body: some View {
        Circle()
            .fill(AgentStyle.color(name))
            .frame(width: size, height: size)
            .overlay(Text(AgentStyle.initial(name)).font(.system(size: size * 0.6, weight: .bold)).foregroundStyle(.white))
    }
}
