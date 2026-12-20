import AppKit
import SwiftUI

/// Turns off the table's own selection highlight for the SwiftUI `List` it sits in, so rows can draw Things' soft,
/// rounded highlight within the content column instead of a full-width bar. Place it in any row's background.
struct TableHighlightOff: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) { (nsView as? Probe)?.tune() }

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tune()
        }

        func tune() {
            DispatchQueue.main.async { [weak self] in
                var view = self?.superview
                while let v = view {
                    if let table = v as? NSTableView {
                        if table.selectionHighlightStyle != .none { table.selectionHighlightStyle = .none }
                        return
                    }
                    view = v.superview
                }
            }
        }
    }
}

/// Things' selection: a soft rounded highlight, grey when the window isn't key.
struct RowHighlight: ViewModifier {
    let selected: Bool
    @Environment(\.appearsActive) private var active

    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(selected ? (active ? Color.accentColor.opacity(0.2) : Color.secondary.opacity(0.14)) : .clear)
        )
    }
}
