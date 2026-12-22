import BureauKit
import SwiftUI

/// The add button, after Things' Magic Plus: tap for a new to-do in this list, or drag it between two rows to put one
/// exactly there, or onto the Inbox that appears in the other corner.
struct AddButton: View {
    let model: ScreenModel
    @State private var offset: CGSize = .zero
    @State private var dragging = false
    @State private var overInbox = false
    @State private var inbox: CGRect = .zero

    var body: some View {
        Image(systemName: "plus")
            .font(.title.weight(.medium))
            .foregroundStyle(.white)
            .frame(width: 62, height: 62)
            .glassEffect(.regular.tint(Palette.blue).interactive(), in: .circle)
            .scaleEffect(dragging ? 1.12 : 1)
            .offset(offset)
            .gesture(drag)
            .onTapGesture { model.newTodo() }
            .background(alignment: .bottomLeading) { if dragging { inboxTarget } }
            .sensoryFeedback(.selection, trigger: model.insertion?.spot)
            .sensoryFeedback(.impact, trigger: dragging)
            .accessibilityElement()
            .accessibilityLabel("New To-Do")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { model.newTodo() }
    }

    private var inboxTarget: some View {
        Label("Inbox", systemImage: "tray")
            .font(.headline)
            .padding(.horizontal, 18).frame(height: 50)
            .glassEffect(overInbox ? .regular.tint(Palette.blue) : .regular, in: .capsule)
            .fixedSize()
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { inbox = $0 }
            .offset(x: -240)
            .transition(.opacity)
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: .global)
            .onChanged { g in
                if !dragging { withAnimation(.snappy) { dragging = true } }
                offset = g.translation
                overInbox = inbox.insetBy(dx: -20, dy: -20).contains(g.location)
                model.insertion = overInbox ? nil : model.insertion(at: g.location)
            }
            .onEnded { _ in
                let place = model.insertion
                model.insertion = nil
                if overInbox { model.go(to: .inbox); model.newTodo() } else if let place { model.newTodo(at: place) }
                overInbox = false
                withAnimation(.snappy) { dragging = false; offset = .zero }
            }
    }
}

extension ScreenModel {
    /// The gap between rows nearest a point in the window, unless it's well away from every row.
    func insertion(at point: CGPoint) -> Insertion? {
        guard shown != nil, session.defaultPlacement != nil else { return nil }
        var best: (Insertion, CGFloat)?
        func consider(_ i: Insertion) {
            let d = abs(i.y - point.y)
            if d < best?.1 ?? 60 { best = (i, d) }
        }
        for s in content.sections {
            if let f = s.todos.first.flatMap({ rowFrames[$0.id] }) { consider(Insertion(section: s.kind, spot: .start, y: f.minY)) }
            for t in s.todos { if let f = rowFrames[t.id] { consider(Insertion(section: s.kind, spot: .after(t.id), y: f.maxY)) } }
        }
        return best?.0
    }
}

/// The line showing where the add button will put a to-do.
struct InsertionLine: View {
    let model: ScreenModel

    var body: some View {
        GeometryReader { geo in
            if let i = model.insertion {
                let frame = geo.frame(in: .global)
                Capsule().fill(Palette.blue)
                    .frame(width: min(geo.size.width - 32, 660), height: 4)
                    .position(x: geo.size.width / 2, y: i.y - frame.minY)
                    .animation(.snappy(duration: 0.15), value: i.y)
            }
        }
        .allowsHitTesting(false)
    }
}
