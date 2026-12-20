import Foundation
import Sparkle

/// Updates for the Developer ID build, from the feed in `Info.plist` (`SUFeedURL`), checked against `SUPublicEDKey`.
///
/// Only the release identity ever checks. Local builds are `com.merimerimeri.bureau.mac.dev`, ad-hoc or team signed,
/// so they couldn't install a release anyway, and must never replace themselves with the Bureau in /Applications.
@MainActor
enum Updates {
    static let releaseBundleID = "com.merimerimeri.bureau.mac"

    private static let controller = SPUStandardUpdaterController(
        startingUpdater: canCheck, updaterDelegate: nil, userDriverDelegate: nil
    )

    /// A release build with a feed and a key. Anything else never starts the updater.
    static var canCheck: Bool {
        #if DEBUG
        false
        #else
        let info = Bundle.main.infoDictionary ?? [:]
        let key = info["SUPublicEDKey"] as? String ?? ""
        let feed = info["SUFeedURL"] as? String ?? ""
        return Bundle.main.bundleIdentifier == releaseBundleID && !key.isEmpty && !feed.isEmpty
        #endif
    }

    /// `controller` is lazy, and Sparkle's scheduled checks only run once it exists.
    static func start() {
        guard canCheck else { return }
        _ = controller
    }

    static func check() {
        guard canCheck else { return }
        controller.checkForUpdates(nil)
    }
}
