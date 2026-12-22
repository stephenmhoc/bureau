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
/// SwiftUI's `List` asserts there. So `draggingExited:` switches back to the plain style for that one call. The gap closes
/// as the drag leaves, and opens again when it comes back.
///
/// SwiftUI's own table class is private, so its methods are wrapped at run time, once, and only do something different
/// for the tables tuned here. A table is never given another class of its own: AppKit observes these tables, which works
/// by changing their class too, and the two together crash.
@MainActor
enum GapDragFeedback {
    private static let tuned = NSHashTable<NSTableView>.weakObjects()
    private static var wrapped: Set<ObjectIdentifier> = []

    static func enable(on table: NSTableView) {
        guard let base = plainClass(of: table) else { return }
        if wrapped.insert(ObjectIdentifier(base)).inserted {
            wrapExit(of: base)
            FadeInPlace.wrap(base)
        }
        tuned.add(table)
        if table.draggingDestinationFeedbackStyle != .gap { table.draggingDestinationFeedbackStyle = .gap }
    }

    static func isTuned(_ table: AnyObject) -> Bool { (table as? NSTableView).map(tuned.contains) ?? false }

    /// The table's class without the one AppKit puts in front of it while it's observed.
    private static func plainClass(of table: NSTableView) -> AnyClass? {
        var c: AnyClass? = object_getClass(table)
        while let now = c, NSStringFromClass(now).hasPrefix("NSKVONotifying_") { c = class_getSuperclass(now) }
        return c
    }

    private static func wrapExit(of base: AnyClass) {
        let selector = #selector(NSDraggingDestination.draggingExited(_:))
        typealias Exited = @convention(c) (AnyObject, Selector, NSDraggingInfo?) -> Void
        replace(selector, in: base) { original in
            let original = unsafeBitCast(original, to: Exited.self)
            let block: @convention(block) (NSTableView, NSDraggingInfo?) -> Void = { table, info in
                guard isTuned(table) else { return original(table, selector, info) }
                // The class's own implementation with the plain style, then back to the gap.
                table.draggingDestinationFeedbackStyle = .regular
                original(table, selector, info)
                table.draggingDestinationFeedbackStyle = .gap
            }
            return imp_implementationWithBlock(block)
        }
    }

    /// Puts `make`'s implementation, given the one there now, in this class alone and not in those it inherits from.
    static func replace(_ selector: Selector, in base: AnyClass, with make: (IMP) -> IMP) {
        guard let method = class_getInstanceMethod(base, selector) else { return }
        class_replaceMethod(base, selector, make(method_getImplementation(method)), method_getTypeEncoding(method))
    }
}

/// Rows that arrive or leave fade where they are while the rows around them slide, as in Things: a to-do's card grows
/// out of its row, and a done to-do fades as the rows below close up. SwiftUI's `List` asks the table to slide them as
/// well, the leaving row up under the one above and the arriving one down from it, which made a card drop in from
/// above its row. So a tuned table keeps the fade and drops the slide.
///
/// A closing card goes at once instead, as in Things, where the card's edges vanish and its title settles into the
/// row: fading, it showed its title doubled with the row's.
enum FadeInPlace {
    /// The views marking cards, from `CardMarker`.
    private static let cards = NSHashTable<NSView>.weakObjects()

    static func wrap(_ base: AnyClass) {
        for name in ["insertRowsAtIndexes:withAnimation:", "removeRowsAtIndexes:withAnimation:"] {
            let selector = NSSelectorFromString(name), removing = name.hasPrefix("remove")
            typealias Change = @convention(c) (AnyObject, Selector, NSIndexSet, UInt) -> Void
            GapDragFeedback.replace(selector, in: base) { original in
                let original = unsafeBitCast(original, to: Change.self)
                let block: @convention(block) (AnyObject, NSIndexSet, UInt) -> Void = { table, rows, options in
                    let animation = MainActor.assumeIsolated {
                        guard GapDragFeedback.isTuned(table) else { return options }
                        return removing && holdsCard(table as? NSTableView, rows) ? 0 : fadeOnly(options)
                    }
                    original(table, selector, rows, animation)
                }
                return imp_implementationWithBlock(block)
            }
        }
    }

    /// The options without any slide; a fade stays a fade, and no animation stays none.
    nonisolated static func fadeOnly(_ raw: UInt) -> UInt {
        let slides: NSTableView.AnimationOptions = [.slideUp, .slideDown, .slideLeft, .slideRight]
        return NSTableView.AnimationOptions(rawValue: raw).subtracting(slides).rawValue
    }

    static func mark(_ view: NSView) { cards.add(view) }

    /// Whether a card is in the rows leaving. It starts from the cards and asks where they are: by now the table counts
    /// only the rows that stay, and asking it for one past the end (`rowView(atRow:)`) raises an exception, which ends
    /// the app. A card in such a row has no index any more, so it's leaving too.
    private static func holdsCard(_ table: NSTableView?, _ rows: NSIndexSet) -> Bool {
        guard let table else { return false }
        return cards.allObjects.contains { card in
            guard card.isDescendant(of: table) else { return false }
            let row = table.row(for: card)
            return row < 0 || row >= table.numberOfRows || rows.contains(row)
        }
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
