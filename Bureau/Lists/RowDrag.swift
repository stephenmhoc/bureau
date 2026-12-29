import BureauKit
import SwiftUI
import UIKit

/// Picking to-dos up from the list. One UIKit drag interaction for the whole scroll view, because SwiftUI's shrinks
/// what's under the finger, can't take more rows into a drag already going, and doesn't say when one is called off.
/// Hold one to pick it up, tap others to add them, and drop them anywhere, in this window or another.
struct RowDrag: UIViewRepresentable {
    let model: ScreenModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> Probe {
        let v = Probe()
        v.isUserInteractionEnabled = false
        v.found = { [weak c = context.coordinator] in c?.attach(to: $0) }
        return v
    }

    func updateUIView(_ view: Probe, context: Context) {}

    static func dismantleUIView(_ view: Probe, coordinator: Coordinator) { coordinator.detach() }

    /// Finds the scroll view it's inside.
    final class Probe: UIView {
        var found: ((UIScrollView) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            guard window != nil else { return }
            var v = superview
            while let s = v, !(s is UIScrollView) { v = s.superview }
            if let s = v as? UIScrollView { found?(s) }
        }
    }

    final class Coordinator: NSObject, UIDragInteractionDelegate {
        private let model: ScreenModel
        private weak var view: UIScrollView?
        private var interaction: UIDragInteraction?

        init(model: ScreenModel) { self.model = model }

        func attach(to scroll: UIScrollView) {
            guard view !== scroll else { return }
            detach()
            let i = UIDragInteraction(delegate: self)
            i.isEnabled = true   // off by default on the iPhone
            scroll.addInteraction(i)
            (view, interaction) = (scroll, i)
        }

        func detach() {
            // One that's under way goes on over the next list, and needs this to end it.
            if model.rowDrag !== self, let interaction { view?.removeInteraction(interaction) }
            interaction = nil
        }

        private func todo(at point: CGPoint) -> Todo? {
            guard let view, !model.isEditing else { return nil }
            let p = view.convert(point, to: nil)
            return model.content.allTodos.first { model.rowFrames[$0.id]?.contains(p) ?? false }
        }

        private func items(_ ids: [UUID]) -> [UIDragItem] {
            ids.compactMap(model.library.snapshot.todo).map { t in
                let provider = NSItemProvider()
                provider.register(TodoDrag(ids: [t.id], text: t.title))
                let item = UIDragItem(itemProvider: provider)
                item.localObject = t.id
                return item
            }
        }

        // MARK: Beginning and adding

        func dragInteraction(_ i: UIDragInteraction, itemsForBeginning session: any UIDragSession) -> [UIDragItem] {
            guard let view, model.session.list != .logbook, let t = todo(at: session.location(in: view)) else { return [] }
            // The one under the finger leads.
            let ids = model.dragPayload(for: t.id).ids
            return items([t.id] + ids.filter { $0 != t.id })
        }

        func dragInteraction(_ i: UIDragInteraction, itemsForAddingTo session: any UIDragSession, withTouchAt point: CGPoint) -> [UIDragItem] {
            guard let t = todo(at: point), !session.items.contains(where: { $0.localObject as? UUID == t.id }) else { return [] }
            return items([t.id])
        }

        func dragInteraction(_ i: UIDragInteraction, session: any UIDragSession, willAdd items: [UIDragItem], for added: UIDragInteraction) {
            let ids = items.compactMap { $0.localObject as? UUID }
            withAnimation(.easeOut(duration: 0.16)) { model.lifted.formUnion(ids) }
        }

        // MARK: What it looks like

        func dragInteraction(_ i: UIDragInteraction, prefersFullSizePreviewsFor session: any UIDragSession) -> Bool { true }

        func dragInteraction(_ i: UIDragInteraction, previewForLifting item: UIDragItem, session: any UIDragSession) -> UITargetedDragPreview? {
            guard let id = item.localObject as? UUID, let view, let preview = preview(of: id, from: session.location(in: view)) else { return nil }
            // Once it's moving, it tilts a little in the hand.
            item.previewProvider = { [weak self] in self?.tilted(id) }
            return preview
        }

        func dragInteraction(_ i: UIDragInteraction, previewForCancelling item: UIDragItem,
                             withDefault defaultPreview: UITargetedDragPreview) -> UITargetedDragPreview? {
            // Back to its row, if that's still in view.
            guard let id = item.localObject as? UUID, let center = center(of: id), let view else { return defaultPreview }
            return defaultPreview.retargetedPreview(with: UIDragPreviewTarget(container: view, center: center))
        }

        private func center(of id: UUID) -> CGPoint? {
            guard let view, let f = model.rowFrames[id] else { return nil }
            return view.convert(CGPoint(x: f.midX, y: f.midY), from: nil)
        }

        private func image(of id: UUID, tilt: Double) -> (UIImageView, CGFloat)? {
            guard let view, let t = model.library.snapshot.todo(id) else { return nil }
            // One of the selection can be out of sight, and then has no frame.
            let row = model.rowFrames[id]?.width ?? 380, width = tilt == 0 ? row : min(row, 380)
            let content = TodoRow(todo: t, model: model)
                .environment(model.library)
                .environment(\.colorScheme, view.traitCollection.userInterfaceStyle == .dark ? .dark : .light)
                .environment(\.dynamicTypeSize, DynamicTypeSize(view.traitCollection.preferredContentSizeCategory) ?? .large)
                .frame(width: width)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.trayRow))
                .rotationEffect(.degrees(tilt))
                .padding(tilt == 0 ? 0 : 8)
            let r = ImageRenderer(content: content)
            r.scale = view.traitCollection.displayScale
            guard let image = r.uiImage else { return nil }
            return (UIImageView(image: image), width)
        }

        private func preview(of id: UUID, from finger: CGPoint) -> UITargetedDragPreview? {
            let center = center(of: id) ?? finger
            guard let view, let (image, _) = image(of: id, tilt: 0) else { return nil }
            let p = UIDragPreviewParameters()
            p.backgroundColor = .clear
            p.visiblePath = UIBezierPath(roundedRect: image.bounds, cornerRadius: 14)
            return UITargetedDragPreview(view: image, parameters: p, target: UIDragPreviewTarget(container: view, center: center))
        }

        private func tilted(_ id: UUID) -> UIDragPreview? {
            guard let (image, width) = image(of: id, tilt: -1.5) else { return nil }
            let p = UIDragPreviewParameters()
            p.backgroundColor = .clear
            let path = UIBezierPath(roundedRect: CGRect(x: -width / 2, y: -(image.bounds.height - 16) / 2, width: width, height: image.bounds.height - 16),
                                    cornerRadius: 14)
            path.apply(CGAffineTransform(rotationAngle: -1.5 * .pi / 180).concatenating(CGAffineTransform(translationX: image.bounds.midX, y: image.bounds.midY)))
            p.visiblePath = path
            p.shadowPath = path
            return UIDragPreview(view: image, parameters: p)
        }

        /// It has moved. Before that, letting go ends nothing, so nothing would bring a faint row back.
        func dragInteraction(_ i: UIDragInteraction, sessionWillBegin session: any UIDragSession) {
            model.rowDrag = self
            let ids = session.items.compactMap { $0.localObject as? UUID }
            withAnimation(.easeOut(duration: 0.16)) { model.lifted = Set(ids) }
        }

        // MARK: Ending

        func dragInteraction(_ i: UIDragInteraction, session: any UIDragSession, didEndWith operation: UIDropOperation) {
            model.dragEnded()
            model.putDown()
            model.rowDrag = nil
        }
    }
}
