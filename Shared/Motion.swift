import BureauKit
import SwiftUI

/// Bureau's few animations, kept short and quiet as Things' are: a card opening, a box being checked, rows moving and
/// sections coming and going. Nothing animates on entrance, and Reduce Motion turns all of it off.
enum Motion {
    /// Things' rows follow a critically damped spring that settles in about 0.22s. This one is a little quicker.
    private static let cardTime: TimeInterval = 0.2
    /// A card opening or closing, and rows sliding to make room.
    static func card(reduce: Bool) -> Animation? {
        #if os(macOS)
        reduce ? nil : .smooth(duration: cardTime)
        #else
        // Under a finger a card has more ground to cover, and a little life in its landing.
        reduce ? .easeOut(duration: 0.15) : .spring(duration: 0.32, bounce: 0.18)
        #endif
    }
    /// How far a card has grown out of its row, from 0 to 1, `t` seconds after it opened: the same spring as `card`. The table starts sliding the rows below
    /// a frame after the change, so the card waits a frame too, or its edge runs ahead of them.
    static func cardProgress(_ t: TimeInterval) -> CGFloat {
        let t = t - 1.0 / 60
        guard t > 0 else { return 0 }
        let u = 2 * .pi / cardTime * t
        return min(1, 1 - (1 + u) * exp(-u))
    }
    /// When a card has finished growing.
    static let cardSettles: TimeInterval = 0.25
    /// Rows reordering, moving between sections, arriving or leaving, and sections appearing or disappearing.
    static func rows(reduce: Bool) -> Animation? {
        #if os(macOS)
        reduce ? nil : .smooth(duration: 0.24)
        #else
        reduce ? .easeOut(duration: 0.15) : .spring(duration: 0.3, bounce: 0.12)
        #endif
    }
    #if os(iOS)
    /// Things that follow a finger, and spring back when it lets go.
    static let follow = Animation.interactiveSpring(duration: 0.18)
    static func release(reduce: Bool) -> Animation { reduce ? .easeOut(duration: 0.15) : .spring(duration: 0.34, bounce: 0.26) }
    #endif
    /// A checkbox filling. Things' box fills in about 0.08s, measured frame by frame.
    static func check(reduce: Bool) -> Animation? { reduce ? nil : .easeOut(duration: 0.08) }
    /// A checkbox swelling as it's checked, then settling: about 0.18s in all in Things, peaking near 1.15×.
    enum Pop {
        static let scale: CGFloat = 1.15
        static let swell: TimeInterval = 0.07
        static let settle: TimeInterval = 0.11
    }
    /// Quick Find appearing.
    static func popover(reduce: Bool) -> Animation? { reduce ? nil : .snappy(duration: 0.15) }
}

/// What a list's rows look like, as far as animating them goes: which rows are in which section, in order, and which
/// projects are listed. Text and other fields aren't in it, so typing never animates anything.
struct ListLayoutKey: Equatable {
    var sections: [ListSection.Kind]
    var rows: [[UUID]]
    var projects: [UUID]
    /// Today's line for what isn't in Focus.
    var hasRest: Bool

    init(_ content: ListContent, projects: [UUID] = []) {
        sections = content.sections.map(\.kind)
        rows = content.sections.map { $0.todos.map(\.id) }
        hasRest = content.rest != nil
        self.projects = content.projects.map(\.id) + projects
    }
}

/// Where a new to-do's card is shown, so its card animates in and out like a to-do's.
struct DraftSpot: Equatable {
    var section: ListSection.Kind
    var after: UUID?
}
