import SwiftUI

/// Things' swipes: right for When, left to select. The row follows the finger over the action's colour, and once it's
/// far enough the icon pops with a tap you can feel; letting go there does it, and anywhere sooner springs back.
struct SwipeRow: ViewModifier {
    let isEnabled: Bool
    let when: () -> Void
    let select: () -> Void
    @State private var x: CGFloat = 0
    @State private var armed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let threshold: CGFloat = 72

    func body(content: Content) -> some View {
        content
            .offset(x: x)
            .background { backdrop }
            .gesture(SidewaysPan(isEnabled: isEnabled, changed: follow, ended: release))
            .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
            .accessibilityAction(named: "When", when)
            .accessibilityAction(named: "Select", select)
    }

    private var backdrop: some View {
        let right = x > 0
        return ZStack(alignment: right ? .leading : .trailing) {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(armed ? (right ? Palette.star : Palette.blue) : Palette.pill)
                .frame(width: max(0, abs(x) - 6))
            Glyph(right ? "calendar" : "checkmark", size: 24)
                .foregroundStyle(armed ? .white : Palette.muted)
                .scaleEffect(armed ? 1.15 : 0.6 + 0.35 * min(1, abs(x) / Self.threshold))
                .opacity(min(1, abs(x) / 36))
                // In the middle of the colour, as far as it goes.
                .padding(right ? .leading : .trailing, max(0, (abs(x) - 6) / 2 - 12))
        }
        .frame(maxWidth: .infinity, alignment: right ? .leading : .trailing)
        .opacity(x == 0 ? 0 : 1)
        .animation(.spring(duration: 0.25, bounce: 0.45), value: armed)
    }

    private func follow(_ dx: CGFloat) {
        // Freely up to the threshold, then more and more reluctantly.
        let limit = Self.threshold + 16, d = abs(dx)
        let pulled = d <= limit ? d : limit + (1 - 1 / ((d - limit) * 0.55 / 90 + 1)) * 90
        withAnimation(Motion.follow) { x = dx < 0 ? -pulled : pulled }
        let far = d >= Self.threshold
        if far != armed { armed = far }
    }

    private func release(_ dx: CGFloat, _ velocity: CGFloat) {
        let act = armed && dx != 0
        // The colour stays on until the row has slid back over it.
        withAnimation(Motion.release(reduce: reduceMotion), completionCriteria: .logicallyComplete) { x = 0 } completion: { armed = false }
        if act { if dx > 0 { when() } else { select() } }
    }
}
