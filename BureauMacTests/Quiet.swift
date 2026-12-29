import Foundation

/// Until the main thread has had nothing much to do for a moment: a window has laid out and drawn, and what was typed is
/// styled. An animation, or something the app waits for on purpose, needs a time of its own.
@MainActor func quiet(atMost limit: Duration = .seconds(2)) async throws {
    let clock = ContinuousClock(), end = clock.now + limit
    var calm = 0
    while calm < 3, clock.now < end {
        let start = clock.now
        try await Task.sleep(for: .milliseconds(6))
        calm = clock.now - start < .milliseconds(12) ? calm + 1 : 0
    }
}
