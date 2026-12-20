import BureauKit
import SwiftUI

/// Bureau's few animations, kept short and quiet as Things' are: a card opening, a box being checked, rows moving and
/// sections coming and going. Nothing animates on entrance, and Reduce Motion turns all of it off.
enum Motion {
    /// A card opening or closing, and rows sliding to make room.
    static func card(reduce: Bool) -> Animation? { reduce ? nil : .smooth(duration: 0.24) }
    /// Rows reordering, moving between sections, arriving or leaving, and sections appearing or disappearing.
    static func rows(reduce: Bool) -> Animation? { reduce ? nil : .smooth(duration: 0.3) }
    /// A checkbox filling.
    static func check(reduce: Bool) -> Animation? { reduce ? nil : .snappy(duration: 0.16) }
    /// Quick Find appearing.
    static func popover(reduce: Bool) -> Animation? { reduce ? nil : .snappy(duration: 0.18) }
}

/// What a list's rows look like, as far as animating them goes: which rows are in which section, in order, and which
/// projects are listed. Text and other fields aren't in it, so typing never animates anything.
struct ListLayoutKey: Equatable {
    var sections: [ListSection.Kind]
    var rows: [[UUID]]
    var projects: [UUID]

    init(_ content: ListContent, projects: [UUID] = []) {
        sections = content.sections.map(\.kind)
        rows = content.sections.map { $0.todos.map(\.id) }
        self.projects = content.projects.map(\.id) + projects
    }
}

/// Where a new to-do's card is shown, so its card animates in and out like a to-do's.
struct DraftSpot: Equatable {
    var section: ListSection.Kind
    var after: UUID?
}
