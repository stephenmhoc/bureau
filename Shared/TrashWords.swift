import BureauCore
import BureauKit
import Foundation

/// What a row in the Trash says about what was deleted.
extension TrashItem {
    var kind: String {
        switch ref.type {
        case .area: "Area"
        case .folder: "Folder"
        case .heading: "Heading"
        case .note: "Note"
        case .project: "Project"
        default: "To-Do"
        }
    }

    var symbol: String {
        switch ref.type {
        case .area: areaSymbol(title)
        case .folder: "folder"
        case .heading: "text.line.first.and.arrowtriangle.forward"
        case .note: "note.text"
        default: "circle"
        }
    }

    var name: String { title.isEmpty ? "New \(kind)" : title }

    /// "Note in Recipes", "To-Do in the Inbox".
    var kindAndPlace: String {
        if isJournal { return "Journal entry" }
        if !place.isEmpty { return "\(kind) in \(place.joined(separator: " › "))" }
        return ref.type == .todo || ref.type == .note ? "\(kind) in the Inbox" : kind
    }

    /// Whether there's more of it than its row says.
    var canOpen: Bool { !lines.isEmpty || !inside.isEmpty }

    /// Its name, and for a done to-do and for what's inside something else, what can only be seen: for VoiceOver.
    func spokenName(isInside: Bool) -> String {
        let state = todo?.state == .completed ? "Completed" : todo?.state == .canceled ? "Canceled" : nil
        return [name, isInside ? kind : nil, state].compactMap(\.self).joined(separator: ", ")
    }

    /// "Deleted 3:15pm", "Deleted Yesterday".
    func deletedText(in library: Library) -> String {
        "Deleted \(DayText.edited(deletedAt, today: library.today, calendar: library.calendar))"
    }
}
