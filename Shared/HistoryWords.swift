import BureauCore
import BureauKit
import Foundation

/// What a note's History and its review badges say, the same on every device.
@MainActor
enum HistoryWords {
    static let changedInTwoPlaces = "Changed in two places"
    static let greenIsNew = "Green is what only it has."
    static let use = "Use This Version", dismiss = "Dismiss", copy = "Copy This Version"
    static let keep = "Keep", undo = "Undo", keepIt = "Keep It"
    static let couldntUndo = "This couldn’t be undone, because the same lines changed later. The text from before it was set aside as a version of its own."
    static let onlySpacing = "Only blank lines changed"
    static let editsKeptStay = "Edits you kept stay as they are"
    static let tryAgain = "Try Again"
    static let changedMeanwhile = "The note changed while this version was loading, so it wasn’t used. Try again."
    static let couldntLoadChange = "Couldn’t load this change.", couldntLoadVersion = "Couldn’t load this version. Try again when you’re online."
    static let couldntUndoAll = "Older edits couldn’t be read, so nothing was undone. Try again when you’re online."
    static let stillOffline = "You’re offline. What you decide is sent later."

    static func setAside(_ item: NoteHistoryModel.Item) -> String {
        "This version, from \(item.isThisDevice ? thisDevice : item.name), couldn’t be merged with the note, so it was set aside. " + greenIsNew
    }

    /// What an agent did, after its name. - Parameter diff: nil while it's loading.
    static func did(_ item: NoteHistoryModel.Item, _ diff: NoteDiff?) -> String {
        // The text a note began with has nothing to be compared with.
        item.revision.id == 0 ? "wrote this note" : diff?.summary ?? "changed the text"
    }

    /// What I made of it, once I have.
    static func settled(_ item: NoteHistoryModel.Item) -> String? {
        switch item.review {
        case .kept: item.revision.kind == .conflict ? "Dealt with" : "You kept this"
        case .undone: item.isWaiting ? "Undone once this syncs" : "You undid this"
        default: nil
        }
    }

    static func undoRemaining(of agent: String) -> String { "Undo \(agent)’s Remaining Edits" }
    static func showAll(_ lines: Int) -> String { "Show All \(lines) Lines" }

    /// - Parameter day: "today", "yesterday" or a date.
    static func mine(_ items: [NoteHistoryModel.Item], day: String) -> String {
        "Your \(items.count == 1 ? "edit" : "\(items.count) edits") on \(items[0].isThisDevice ? thisDevice : items[0].name), \(day)"
    }

    /// Instead of the list, when there's nothing to list. nil while it loads.
    static func empty(_ phase: HistoryModel.Phase, isConnected: Bool = true) -> (title: String, symbol: String, why: String)? {
        switch phase {
        case .loading: nil
        case .loaded: ("No history yet", "clock", "It starts once this note has synced.")
        case .offline where !isConnected: ("Not connected", "icloud.slash", "History is kept on your server. Connect Bureau to it in Settings.")
        case .offline: ("You’re offline", "icloud.slash", "History is kept on your server, and shows when Bureau can reach it.")
        case .failed(let why): ("Couldn’t load History", "exclamationmark.triangle", why)
        }
    }

    /// The badge that opens History: "2 edits to review, changed in two places". nil when nothing waits for me.
    /// - Parameter short: one count for both kinds, for a line with no room to name them.
    static func toReview(_ left: (edits: Int, conflicts: Int), short: Bool = false) -> String? {
        if left.edits + left.conflicts == 0 { return nil }
        if short { return "\(left.edits + left.conflicts) to review" }
        let edits = left.edits == 0 ? nil : left.edits == 1 ? "1 edit to review" : "\(left.edits) edits to review"
        guard left.conflicts > 0 else { return edits }
        return edits.map { $0 + ", changed in two places" } ?? changedInTwoPlaces
    }
}
