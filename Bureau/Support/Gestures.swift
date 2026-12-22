import SwiftUI
import UIKit

/// A sideways drag on a row that leaves scrolling, and swiping back from the screen's edge, alone.
struct SidewaysPan: UIGestureRecognizerRepresentable {
    var isEnabled = true
    let changed: (CGFloat) -> Void
    /// The distance, and how fast it was going.
    let ended: (CGFloat, CGFloat) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let r = UIPanGestureRecognizer()
        r.maximumNumberOfTouches = 1
        r.delegate = context.coordinator
        return r
    }

    func updateUIGestureRecognizer(_ r: UIPanGestureRecognizer, context: Context) { r.isEnabled = isEnabled }

    func handleUIGestureRecognizerAction(_ r: UIPanGestureRecognizer, context: Context) {
        let x = r.translation(in: r.view).x
        switch r.state {
        case .began, .changed: changed(x)
        case .ended: ended(x, r.velocity(in: r.view).x)
        case .cancelled, .failed: ended(0, 0)
        default: break
        }
    }

    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer else { return false }
            let v = pan.velocity(in: pan.view)
            return abs(v.x) > abs(v.y) * 1.4 && pan.location(in: nil).x > 24
        }

        // Swiping back works from anywhere else on the screen; on a row, the row's own swipe comes first.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && !(other is UIScreenEdgePanGestureRecognizer) && !(other.view is UIScrollView)
        }
    }
}

/// Sliding a finger down the selection circles to take in more rows, instead of scrolling.
struct CirclesPan: UIGestureRecognizerRepresentable {
    let isEnabled: Bool
    /// How wide the column of circles is, from the view's leading edge.
    let width: CGFloat
    /// Where the finger is in the window, and whether the slide just began.
    let moved: (CGPoint, Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Delegate { Delegate(width: width, converter: converter) }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let r = UIPanGestureRecognizer()
        r.maximumNumberOfTouches = 1
        r.delegate = context.coordinator
        return r
    }

    func updateUIGestureRecognizer(_ r: UIPanGestureRecognizer, context: Context) { r.isEnabled = isEnabled }

    func handleUIGestureRecognizerAction(_ r: UIPanGestureRecognizer, context: Context) {
        guard r.state == .began || r.state == .changed else { return }
        moved(context.converter.location(in: .global), r.state == .began)
    }

    final class Delegate: NSObject, UIGestureRecognizerDelegate {
        let width: CGFloat
        private let converter: CoordinateSpaceConverter
        init(width: CGFloat, converter: CoordinateSpaceConverter) { (self.width, self.converter) = (width, converter) }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            // The recognizer's own view is the whole screen.
            (0 ..< width).contains(converter.location(in: .local).x)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other.view is UIScrollView
        }
    }
}

/// A tap with two fingers: undo.
struct TwoFingerTap: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let r = UITapGestureRecognizer()
        r.numberOfTouchesRequired = 2
        return r
    }

    func handleUIGestureRecognizerAction(_ r: UITapGestureRecognizer, context: Context) { if r.state == .ended { action() } }
}

/// Keeps swiping back working in a stack whose bar is hidden, which otherwise turns it off.
/// It also makes a dark screen's status bar light.
struct SwipeBackEnabler: UIViewControllerRepresentable {
    var isNight = false

    func makeUIViewController(context: Context) -> Controller {
        let c = Controller()
        c.isNight = isNight
        return c
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController, UIGestureRecognizerDelegate {
        var isNight = false

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            enable()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            enable()
        }

        private func enable() {
            guard let nav = navigationController else { return }
            if isNight, let screen = sequence(first: self as UIViewController, next: \.parent).first(where: { $0.parent === nav }) {
                screen.overrideUserInterfaceStyle = .dark
                screen.setNeedsStatusBarAppearanceUpdate()
            }
            for g in [nav.interactivePopGestureRecognizer, nav.interactiveContentPopGestureRecognizer] {
                g?.delegate = self
                g?.isEnabled = true
            }
        }

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let nav = navigationController, nav.viewControllers.count > 1, nav.transitionCoordinator == nil else { return false }
            guard let pan = g as? UIPanGestureRecognizer, !(g is UIScreenEdgePanGestureRecognizer) else { return true }
            let v = pan.velocity(in: pan.view)
            return v.x > abs(v.y) * 1.4
        }
    }
}
