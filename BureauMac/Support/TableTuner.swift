import AppKit
import ObjectiveC
import SwiftUI

/// Tunes the table under the SwiftUI `List` it sits in. It turns off the table's own selection highlight, so rows can
/// draw Things' soft, rounded highlight within the content column instead of a full-width bar, and makes a drag open
/// a gap where the rows will land, sliding them apart as in Things, instead of drawing an insertion line, and makes rows
/// that arrive or leave fade in place (`FadeInPlace`). Place it in any row's background.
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
                        GapDragFeedback.enable(on: table)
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

/// Things' drag feedback: the rows slide apart to open a gap where the dragged to-dos will land.
///
/// AppKit's `.gap` style does this, but when a drag leaves a gap-style table AppKit asks it to try the drop, and
/// SwiftUI's `List` asserts there. So the table gets a subclass, made at run time because SwiftUI's own table class
/// is private, whose `draggingExited:` switches back to the plain style for that one call. The gap closes as the drag
/// leaves, and opens again when it comes back.
enum GapDragFeedback {
    private static let suffix = "_BureauGapDrag"

    @MainActor static func enable(on table: NSTableView) {
        guard let base: AnyClass = object_getClass(table) else { return }
        let baseName = NSStringFromClass(base)
        if !baseName.hasSuffix(suffix) {
            guard let sub = subclass(of: base, named: baseName + suffix) else { return }
            object_setClass(table, sub)
        }
        if table.draggingDestinationFeedbackStyle != .gap { table.draggingDestinationFeedbackStyle = .gap }
    }

    private static func subclass(of base: AnyClass, named name: String) -> AnyClass? {
        if let existing = NSClassFromString(name) { return existing }
        guard let sub = objc_allocateClassPair(base, name, 0) else { return nil }
        let selector = #selector(NSDraggingDestination.draggingExited(_:))
        guard let method = class_getInstanceMethod(base, selector) else { return nil }
        typealias Exited = @convention(c) (AnyObject, Selector, NSDraggingInfo?) -> Void
        let block: @convention(block) (NSTableView, NSDraggingInfo?) -> Void = { table, info in
            // Call the class's own implementation with the plain style, then return to the gap.
            let original = unsafeBitCast(method_getImplementation(method), to: Exited.self)
            table.draggingDestinationFeedbackStyle = .regular
            original(table, selector, info)
            table.draggingDestinationFeedbackStyle = .gap
        }
        class_addMethod(sub, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
        FadeInPlace.add(to: sub, base: base)
        // Keep `-class` answering with the original class, so SwiftUI and AppKit see the table they made.
        let getClass: @convention(block) (AnyObject) -> AnyClass = { _ in base }
        if let classMethod = class_getInstanceMethod(base, NSSelectorFromString("class")) {
            class_addMethod(sub, NSSelectorFromString("class"), imp_implementationWithBlock(getClass), method_getTypeEncoding(classMethod))
        }
        objc_registerClassPair(sub)
        return sub
    }
}

/// Rows that arrive or leave fade where they are while the rows around them slide, as in Things: a to-do's card grows
/// out of its row, and a done to-do fades as the rows below close up. SwiftUI's `List` asks the table to slide them as
/// well, the leaving row up under the one above and the arriving one down from it, which made a card drop in from
/// above its row. So the table's subclass keeps the fade and drops the slide.
///
/// A closing card goes at once instead, as in Things, where the card's edges vanish and its title settles into the
/// row: fading, it showed its title doubled with the row's.
enum FadeInPlace {
    /// The views marking cards, from `CardMarker`.
    private static let cards = NSHashTable<NSView>.weakObjects()

    static func add(to sub: AnyClass, base: AnyClass) {
        for name in ["insertRowsAtIndexes:withAnimation:", "removeRowsAtIndexes:withAnimation:"] {
            let selector = NSSelectorFromString(name)
            guard let method = class_getInstanceMethod(base, selector) else { continue }
            let removing = name.hasPrefix("remove")
            typealias Change = @convention(c) (AnyObject, Selector, NSIndexSet, UInt) -> Void
            let block: @convention(block) (AnyObject, NSIndexSet, UInt) -> Void = { table, rows, options in
                let original = unsafeBitCast(method_getImplementation(method), to: Change.self)
                let closing = removing && MainActor.assumeIsolated { holdsCard(table as? NSTableView, rows) }
                original(table, selector, rows, closing ? 0 : fadeOnly(options))
            }
            class_addMethod(sub, selector, imp_implementationWithBlock(block), method_getTypeEncoding(method))
        }
    }

    /// The options without any slide; a fade stays a fade, and no animation stays none.
    nonisolated static func fadeOnly(_ raw: UInt) -> UInt {
        let slides: NSTableView.AnimationOptions = [.slideUp, .slideDown, .slideLeft, .slideRight]
        return NSTableView.AnimationOptions(rawValue: raw).subtracting(slides).rawValue
    }

    static func mark(_ view: NSView) { cards.add(view) }

    private static func holdsCard(_ table: NSTableView?, _ rows: NSIndexSet) -> Bool {
        guard let table else { return false }
        let rowViews = rows.compactMap { table.rowView(atRow: $0, makeIfNecessary: false) }
        return cards.allObjects.contains { card in rowViews.contains { card.isDescendant(of: $0) } }
    }
}

/// Marks a to-do's card for `FadeInPlace`, so it goes at once when it closes. Place it in the card's background.
struct CardMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        FadeInPlace.mark(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
