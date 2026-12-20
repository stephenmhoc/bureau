import AppKit
import ObjectiveC
import SwiftUI

/// Tunes the table under the SwiftUI `List` it sits in. It turns off the table's own selection highlight, so rows can
/// draw Things' soft, rounded highlight within the content column instead of a full-width bar, and makes a drag open
/// a gap where the rows will land, sliding them apart as in Things, instead of drawing an insertion line. Place it in
/// any row's background.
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
        // Keep `-class` answering with the original class, so SwiftUI and AppKit see the table they made.
        let getClass: @convention(block) (AnyObject) -> AnyClass = { _ in base }
        if let classMethod = class_getInstanceMethod(base, NSSelectorFromString("class")) {
            class_addMethod(sub, NSSelectorFromString("class"), imp_implementationWithBlock(getClass), method_getTypeEncoding(classMethod))
        }
        objc_registerClassPair(sub)
        return sub
    }
}
