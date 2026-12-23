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
        .accessibilityLabel(state == .completed ? "Completed" : state == .canceled ? "Canceled" : state == .suggested ? "Add" : "Complete")
    }

    /// How far beyond the box a click or tap still counts: 44pt across for a finger.
    private var slop: CGFloat {
        #if os(macOS)
        -4
        #else
        min(0, (size - 44) / 2)
        #endif
    }

    #if os(macOS)
    private static let drawsTick = false
    #else
    /// The tick is drawn as if by hand rather than popping in.
    private static let drawsTick = true
    #endif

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
                RoundedRectangle(cornerRadius: size * 0.3)
                    .fill(state == .completed || state == .canceled ? Palette.blue : Palette.checkFill)
                RoundedRectangle(cornerRadius: size * 0.3)
                    .strokeBorder(Palette.checkBorder, lineWidth: size > 20 ? 1.7 : 1.5)
                    .opacity(state == .completed || state == .canceled ? 0 : 1)
                #if os(iOS)
                Tick()
                    .trim(from: 0, to: state == .completed ? 1 : 0)
                    .stroke(.white, style: StrokeStyle(lineWidth: size * 0.115, lineCap: .round, lineJoin: .round))
                    .opacity(state == .completed ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2).delay(state == .completed ? 0.05 : 0), value: state)
                #endif
                if state == .completed, !Self.drawsTick {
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

#if os(iOS)
/// The mockups' tick.
private nonisolated struct Tick: Shape {
    func path(in r: CGRect) -> Path {
        let u = r.width / 16
        var p = Path()
        p.move(to: CGPoint(x: 4 * u, y: 8.4 * u))
        p.addLine(to: CGPoint(x: 6.8 * u, y: 11.2 * u))
        p.addLine(to: CGPoint(x: 12.2 * u, y: 5.2 * u))
        return p
    }
}
#endif

/// A checkbox darkens while it's held down, as Things' does.
private struct CheckboxStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? -0.12 : 0)
    }
}
