#if DEBUG
import UIKit

/// Writes down every frame the main thread was late for, and when touches begin and end: launch with
/// `-BureauHitches <file>`, which a simulator can write anywhere on the Mac. `scripts/test-lag.sh` reads it.
final class HitchMonitor: NSObject {
    static let shared = HitchMonitor()
    private var link: CADisplayLink?
    private var file: UnsafeMutablePointer<FILE>?
    private var last: CFTimeInterval = 0
    private let start = CACurrentMediaTime()

    static func startIfAsked() {
        guard let path = UserDefaults.standard.string(forKey: "BureauHitches"), shared.link == nil else { return }
        shared.file = fopen(path, "a")
        let link = CADisplayLink(target: shared, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        shared.link = link
        for (name, what) in [(UIResponder.keyboardWillHideNotification, "keyboard will hide"), (UIResponder.keyboardDidHideNotification, "keyboard hid"),
                             (UIResponder.keyboardWillShowNotification, "keyboard will show"), (UIResponder.keyboardDidShowNotification, "keyboard showed")] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in MainActor.assumeIsolated { mark(what) } }
        }
    }

    static func mark(_ what: String) {
        guard let file = shared.file else { return }
        fputs("\(Int((CACurrentMediaTime() - shared.start) * 1000)) \(what)\n", file)
        fflush(file)
    }

    @objc private func tick(_ link: CADisplayLink) {
        // By the clock, not the frame's own time: that says how long the main thread was busy.
        let now = CACurrentMediaTime()
        if last > 0, now - last > 0.034 { Self.mark("late \(Int((now - last) * 1000)) ms") }
        last = now
    }
}
#endif
