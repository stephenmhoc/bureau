import SwiftUI

/// A project's progress, as Things draws it: a ring with a filling wedge.
struct ProgressPie: View {
    let done: Int
    let total: Int
    var tint: Color = Palette.blue
    var lineWidth: CGFloat = 1.5

    var body: some View {
        let fraction = total == 0 ? 0 : Double(done) / Double(total)
        ZStack {
            Circle().strokeBorder(tint, lineWidth: lineWidth)
            PieWedge(fraction: fraction)
                .fill(tint)
                .padding(lineWidth * 2)
        }
        .accessibilityLabel("\(done) of \(total) done")
    }
}

private nonisolated struct PieWedge: Shape {
    var fraction: Double
    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var p = Path()
        guard fraction > 0 else { return p }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        p.move(to: c)
        p.addArc(center: c, radius: min(rect.width, rect.height) / 2, startAngle: .degrees(-90),
                 endAngle: .degrees(-90 + 360 * min(fraction, 1)), clockwise: false)
        p.closeSubpath()
        return p
    }
}
