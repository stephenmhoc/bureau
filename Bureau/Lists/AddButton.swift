import BureauKit
import SwiftUI

/// The add button (.add), after Things' Magic Plus: tap for a new to-do in this list, drag it between two rows to put
/// one exactly there, or onto the Inbox that appears in the other corner, or hold it for a note or a new list.
struct AddButton: View {
    let model: ScreenModel
    @State private var offset: CGSize = .zero
    @State private var dragging = false
    @State private var taps = 0
    /// Let go over a place for it, and on its way there.
    @State private var landing = false
    @GestureState private var holding = false
    @State private var overInbox = false
    @State private var inbox: CGRect = .zero
    @State private var inboxWidth: CGFloat = 113
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let size: CGFloat = 56

    var body: some View {
        AddMenu(model: model) { taps += 1 }
            .shadow(color: Color(hex: 0x0050C8, alpha: dragging ? 0.4 : 0), radius: 18, y: 14)
            .scaleEffect(dragging && !reduceMotion ? 1.12 : 1)
            .offset(offset)
            // Where it is gets read as it's tapped: the lists under this one on an iPhone have a button too.
            .background { GeometryReader { geo in Color.clear.onChange(of: taps) { add(from: geo.frame(in: .global)) } } }
            // Over the menu's own touches: moving at once drags, and only staying put opens it.
            .highPriorityGesture(drag)
            // The system can take the drag away, and then it never ends by itself.
            .onChange(of: holding) { _, on in if !on, dragging, !landing { cancel() } }
            .onDisappear { if dragging { model.dragEnded() } }
            .overlay(alignment: .bottomTrailing) { inboxTarget }
            .sensoryFeedback(.impact, trigger: dragging)
            .sensoryFeedback(.selection, trigger: overInbox) { _, over in over }
    }

    private func cancel() {
        model.dragEnded()
        withAnimation(Motion.release(reduce: reduceMotion)) { (offset, dragging, overInbox) = (.zero, false, false) }
    }

    private func add(from frame: CGRect) {
        model.addButtonFrame = frame
        model.newTodo()
    }

    /// At the other end of the list's bottom edge, 20pt in.
    @ViewBuilder private var inboxTarget: some View {
        if dragging, model.library.syncsInbox {
            HStack(spacing: 8) {
                Glyph("tray", size: 20).foregroundStyle(overInbox ? .white : Palette.blue)
                Text("Inbox").foregroundStyle(overInbox ? .white : Palette.ink)
            }
            .font(.body)
            .padding(.horizontal, 18).frame(height: 46)
            .modifier(MockupGlass(shape: .capsule, tint: overInbox ? Palette.blue : nil))
            .scaleEffect(overInbox && !reduceMotion ? 1.1 : 1)
            .animation(.spring(duration: 0.24, bounce: 0.4), value: overInbox)
            .fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { inboxWidth = $0 }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { inbox = $0 }
            .offset(x: 26 + 20 + inboxWidth - max(model.listFrame.width, 300), y: -6)
            .transition(.scale(scale: 0.6, anchor: .leading).combined(with: .opacity))
        }
    }

    private var drag: some Gesture {
        DragGesture(minimumDistance: 6, coordinateSpace: .global)
            .updating($holding) { _, on, _ in on = true }
            .onChanged { g in
                if !dragging || landing {
                    (landing, inbox) = (false, .zero)
                    withAnimation(.spring(duration: 0.24, bounce: 0.4)) { dragging = true }
                }
                withAnimation(Motion.follow) { offset = g.translation }
                overInbox = inbox.insetBy(dx: -20, dy: -20).contains(g.location)
                if overInbox { model.dragEnded() } else { model.dragMoved(to: g.location, addsTodo: true) }
            }
            .onEnded { g in
                if !overInbox { model.scrolledUnderDrag() }
                let place = overInbox ? nil : model.insertion, inboxed = overInbox
                model.dragEnded()
                let start = CGPoint(x: g.startLocation.x + g.translation.width, y: g.startLocation.y + g.translation.height)
                if place != nil || inboxed {
                    landing = true
                    // The card unfolds from right here.
                    model.addButtonFrame = CGRect(x: start.x - Self.size / 2, y: start.y - Self.size / 2, width: Self.size, height: Self.size)
                    if inboxed { model.go(to: .inbox); model.newTodo() } else if let place { model.newTodo(at: place) }
                    // Out of sight under the card; it goes home once it's gone.
                    Task {
                        try? await Task.sleep(for: .milliseconds(120))
                        // Unless it's been picked up again.
                        if landing { (offset, dragging, overInbox, landing) = (.zero, false, false, false) }
                    }
                } else {
                    withAnimation(Motion.release(reduce: reduceMotion)) { dragging = false; offset = .zero }
                }
            }
    }
}

/// The blue circle itself: `add` when tapped, and everything else there is to make when held.
private struct AddMenu: View {
    let model: ScreenModel
    let add: () -> Void

    var body: some View {
        Menu {
            Button("New Note", systemImage: "square.and.pencil") { model.newNote() }
            NewListItems(model: model)
        } label: {
            Glyph("plus", size: 26).foregroundStyle(.white)
                .frame(width: AddButton.size, height: AddButton.size)
                .contentShape(.circle)
                .modifier(MockupGlass(shape: .circle, tint: Palette.blue))
        } primaryAction: { add() }
            .buttonStyle(.plain)
            .accessibilityLabel("New To-Do")
            .accessibilityHint("Hold for a note, a project, a folder or an area")
    }
}

/// Makes a project, a folder for notes or an area. With several areas and none of them shown, there's a project for each. They aren't in a menu
/// of their own unless there are many: sliding past one opens it.
struct NewListItems: View {
    let model: ScreenModel

    var body: some View {
        let areas = model.library.snapshot.areas
        if areas.count < 2 || model.shownArea != nil {
            Button("New Project", systemImage: "circle") { model.newProject() }
        } else if areas.count < 6 {
            ForEach(areas) { a in Button("New Project in \(a.title.isEmpty ? "New Area" : a.title)", systemImage: "circle") { model.newProject(in: a.id) } }
        } else {
            Menu("New Project", systemImage: "circle") {
                ForEach(areas) { a in Button(a.title.isEmpty ? "New Area" : a.title, systemImage: areaSymbol(a.title)) { model.newProject(in: a.id) } }
            }
        }
        Button("New Folder", systemImage: "folder.badge.plus") { model.newFolder() }
        Button("New Area", systemImage: "square.stack") { model.newArea() }
    }
}

/// The add button on the iPhone's lists. Its to-do goes in the Inbox.
struct ListsAddButton: View {
    let model: ScreenModel
    @State private var frame: CGRect = .zero

    var body: some View {
        AddMenu(model: model) { model.addButtonFrame = frame; model.newTodo() }
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame = $0 }
    }
}

extension ScreenModel {
    /// Something's being dragged over the list: finds where it would land, and scrolls near the ends.
    func dragMoved(to point: CGPoint, addsTodo: Bool) {
        held = (point, addsTodo)
        let new = insertion(at: point, addsTodo: addsTodo)
        if new != insertion { withAnimation(.spring(duration: 0.22, bounce: 0.2)) { insertion = new } }
        let edge: CGFloat = 90
        // The add button starts at the bottom, so only going up past the middle, or well into the edge, counts there.
        let bottom = addsTodo ? listFrame.maxY - 60 : listFrame.maxY - edge
        let inside = point.x < listFrame.maxX - (addsTodo ? 110 : 0)
        let direction = point.y < listFrame.minY + edge + 60 ? -1 : point.y > bottom && inside ? 1 : 0
        if direction != autoscroll { autoscroll = direction }
    }

    /// The rows moved under a finger that didn't, so what's nearest it has changed.
    func scrolledUnderDrag() {
        if let held { dragMoved(to: held.point, addsTodo: held.addsTodo) }
    }

    func dragEnded() {
        held = nil
        if insertion != nil { withAnimation(.easeOut(duration: 0.15)) { insertion = nil } }
        if autoscroll != 0 { autoscroll = 0 }
    }

    /// The gap between rows nearest a point in the window, unless it's well away from every row.
    func insertion(at point: CGPoint, addsTodo: Bool = true) -> Insertion? {
        guard shown != nil, !addsTodo || session.defaultPlacement != nil else { return nil }
        if !addsTodo, let restFrame, restFrame.contains(point) { return Insertion(section: .plain, spot: .start, y: restFrame.midY, isOnRest: true) }
        var best: (Insertion, CGFloat)?
        func consider(_ i: Insertion) {
            let d = abs(i.y - point.y)
            if d < best?.1 ?? 60 { best = (i, d) }
        }
        for s in content.sections {
            for (i, t) in s.todos.enumerated() {
                guard let f = rowFrames[t.id] else { continue }
                if i == 0 { consider(Insertion(section: s.kind, spot: .start, y: f.minY, below: t.id)) }
                let next = i + 1 < s.todos.count ? s.todos[i + 1].id : nil
                consider(Insertion(section: s.kind, spot: .after(t.id), y: f.maxY, above: t.id, below: next))
            }
        }
        return best?.0
    }

    /// The place among its section's rows, as drops count them.
    func index(of place: Insertion) -> Int? {
        guard let rows = content.sections.first(where: { $0.kind == place.section })?.todos else { return nil }
        guard case .after(let id) = place.spot else { return 0 }
        return rows.firstIndex { $0.id == id }.map { $0 + 1 }
    }
}

/// The line where what's being dragged will go (.line), with a knob at its start.
struct InsertionLine: View {
    let model: ScreenModel
    let inset: CGFloat

    var body: some View {
        GeometryReader { geo in
            if let i = model.insertion, !i.isOnRest {
                let width = min(geo.size.width - inset * 2, 640) - 16
                Capsule().fill(Palette.blue)
                    .frame(width: width, height: 4)
                    .overlay(alignment: .leading) { Circle().fill(Palette.blue).frame(width: 12, height: 12).offset(x: -5) }
                    .position(x: geo.size.width / 2, y: i.y - geo.frame(in: .global).minY)
                    .transition(.scale(scale: 0.02, anchor: .leading).combined(with: .opacity))
            }
        }
        .allowsHitTesting(false)
    }
}
