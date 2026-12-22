import BureauKit
import SwiftUI
import Testing
import UIKit
@testable import Bureau

/// The list of 5,000 notes on screen: how long each frame of scrolling takes, and a save made while it's showing. By hand, as
/// `NoteSpeedTests` says.
@MainActor @Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["BUREAU_SPEED"] != nil))
struct NoteListSpeedTests {
    @Test func scrollingAndSaving() async throws {
        let made = try NoteSpeedTests.library(notes: 5000), library = made.library, model = ScreenModel(library: library)
        let window = UIWindow(windowScene: try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first))
        window.rootViewController = UIHostingController(rootView: NoteListScreen(model: model, list: .notes, fillsWindow: true).environment(library))
        window.makeKeyAndVisible()
        try await Task.sleep(for: .seconds(1))
        func scroll(in v: UIView) -> UIScrollView? { (v as? UICollectionView) ?? v.subviews.lazy.compactMap(scroll).first }
        let list = try #require(scroll(in: window)), start = list.contentOffset.y
        var frames: [Double] = []
        for i in 1...240 {
            frames.append(NoteSpeedTests.ms {
                list.contentOffset.y = start + CGFloat(i) * 40
                window.layoutIfNeeded()
                CATransaction.flush()
            })
            try await Task.sleep(for: .milliseconds(4))
        }
        NoteSpeedTests.say("a frame of scrolling", frames)
        print("SPEED frames over 8 ms: \(frames.count { $0 > 8 }) of \(frames.count)")
        list.contentOffset.y = start
        try await Task.sleep(for: .milliseconds(300))
        let session = try #require(library.noteSession(made.small))
        var saves: [Double] = [], busy: [Double] = []
        for _ in 0..<20 {
            session.edit(text: session.text + "word ")
            // Everything the main thread does until it's idle again, the list's update with it.
            let monitor = BusyTime()
            saves.append(NoteSpeedTests.ms { session.save() })
            try await Task.sleep(for: .milliseconds(250))
            busy.append(monitor.stop())
        }
        NoteSpeedTests.say("a save with the list showing", saves)
        NoteSpeedTests.say("main thread in the quarter second from it", busy)
    }
}

/// How long the main run loop was awake.
@MainActor final class BusyTime {
    private var total = 0.0, woke = ContinuousClock.now
    private var observer: CFRunLoopObserver?

    init() {
        observer = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .afterWaiting]).rawValue, true, 0) { [weak self] _, activity in
            MainActor.assumeIsolated {
                guard let self else { return }
                if activity == .afterWaiting { self.woke = .now } else { self.add() }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes)
    }

    private func add() { total += Double((ContinuousClock.now - woke).components.attoseconds) / 1e15 }

    func stop() -> Double {
        add()
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), observer, .commonModes)
        return total
    }
}
