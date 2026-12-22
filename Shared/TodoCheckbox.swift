import BureauCore
import BureauKit
import SwiftUI

/// Things' checkbox: a rounded square, filled blue with a tick when done or a cross when canceled, dashed for a
/// suggestion.
struct TodoCheckbox: View {
    let state: TodoState
    let tint: Color
    let size: CGFloat
    let action: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The state drawn. It follows `state` inside the box's own animation: a List cell doesn't animate a change that
    /// arrives with its row's new value, even inside `withAnimation`, so the box filled in a single frame.
    @State private var shown: TodoState
    /// Counts checks, to pop the box once for each.
    @State private var pops = 0

    init(state: TodoState, tint: Color = .blue, size: CGFloat = 18, action: @escaping () -> Void) {
        self.state = state
        self.tint = tint
        self.size = size
        self.action = action
        _shown = State(initialValue: state)
    }

    var body: some View {
        let ring = Palette.blue.opacity(0.28)
        Button(action: action) {
            box(shown)
                .frame(width: size, height: size)
                // Things' tick: as the box fills it swells a little inside a pale ring of its colour, then settles.
                .keyframeAnimator(initialValue: Pop(), trigger: pops) { box, pop in
                    box
                        .background {
                            RoundedRectangle(cornerRadius: size * 0.39, style: .continuous)
                                .fill(ring)
                                .padding(-3)
                                .opacity(pop.ring)
                        }
                        .scaleEffect(pop.scale)
                } keyframes: { _ in
                    KeyframeTrack(\.scale) {
                        CubicKeyframe(Motion.Pop.scale, duration: Motion.Pop.swell)
                        CubicKeyframe(1, duration: Motion.Pop.settle)
                    }
                    KeyframeTrack(\.ring) {
                        LinearKeyframe(1, duration: Motion.Pop.swell * 0.6)
                        LinearKeyframe(1, duration: Motion.Pop.swell * 0.4)
                        LinearKeyframe(0, duration: Motion.Pop.settle)
                    }
                }
                .contentShape(Rectangle().inset(by: slop))
        }
        .buttonStyle(CheckboxStyle())
        .onChange(of: state) { _, new in
            // The row stays where it is until the to-do goes to the Logbook.
            guard let animation = Motion.check(reduce: reduceMotion) else { shown = new; return }
            withAnimation(animation) { shown = new }
            if new == .completed || new == .canceled { pops += 1 }
        }
        .accessibilityLabel(state == .completed ? "Completed" : state == .canceled ? "Canceled" : "Complete")
    }

    /// How far beyond the box a click or tap still counts: 44pt across for a finger.
    private var slop: CGFloat {
        #if os(macOS)
        -4
        #else
        min(0, (size - 44) / 2)
        #endif
    }

    private struct Pop {
        var scale: CGFloat = 1
        var ring: Double = 0
    }

    /// One box whose colour changes, rather than an empty box and a filled one crossfading, which flashed white
    /// halfway.
    @ViewBuilder private func box(_ state: TodoState) -> some View {
        if state == .suggested {
            Circle().strokeBorder(tint, style: StrokeStyle(lineWidth: 1.5, dash: [2.6, 2]))
        } else {
            ZStack {
                RoundedRectangle(cornerRadius: size * 0.28)
                    .fill(state == .completed || state == .canceled ? Palette.blue : Palette.checkFill)
                RoundedRectangle(cornerRadius: size * 0.28)
                    .strokeBorder(Palette.checkBorder, lineWidth: 1.5)
                    .opacity(state == .completed || state == .canceled ? 0 : 1)
                if state == .completed {
                    Image(systemName: "checkmark").font(.system(size: size * 0.55, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                } else if state == .canceled {
                    Image(systemName: "xmark").font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(.white)
                        .transition(.scale(scale: 0.4).combined(with: .opacity))
                }
            }
        }
    }
}

/// A checkbox darkens while it's held down, as Things' does.
private struct CheckboxStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.12 : 0)
    }
}
