import SwiftUI

/// Lays views out in lines, starting a new one when they no longer fit.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4
    var minLineHeight: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        place(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, p) in zip(subviews, place(subviews, width: bounds.width).points) {
            view.place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), anchor: .leading, proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func place(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, points: [CGPoint]) {
        var points: [CGPoint] = [], line: [Int] = [], x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, widest: CGFloat = 0
        func endLine() {
            for i in line { points[i].y = y + height / 2 }
            line = []
        }
        for (i, v) in subviews.enumerated() {
            let size = v.sizeThatFits(ProposedViewSize(width: width, height: nil))
            // The width it asked for comes back rounded.
            if x > 0, x + size.width > width + 1 {
                endLine()
                y += height + lineSpacing
                (x, height) = (0, 0)
            }
            points.append(CGPoint(x: x, y: 0))
            line.append(i)
            x += size.width + spacing
            widest = max(widest, x - spacing)
            height = max(height, size.height, minLineHeight)
        }
        endLine()
        return (CGSize(width: widest, height: y + height), points)
    }
}
