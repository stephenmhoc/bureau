import BureauKit
import Foundation

/// A copy of each new to-do being typed, kept outside the library until it's saved there. If the app dies meanwhile,
/// the next launch puts what was typed in the Inbox, word for word.
@MainActor
enum DraftBackup {
    struct Entry: Codable, Equatable {
        var title = ""
        var notes = ""
        var checklist: [ChecklistItem] = []
    }

    /// The app's own settings, but not with sample data, whose library is thrown away. Tests bring their own.
    static var store: UserDefaults? = UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard
    private static let key = "DraftBackup"
    private static var recovered = false

    static var entries: [String: Entry] {
        get { store?.data(forKey: key).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:] }
        set {
            if newValue.isEmpty { store?.removeObject(forKey: key) }
            else if let data = try? JSONEncoder().encode(newValue) { store?.set(data, forKey: key) }
        }
    }

    /// Once per launch, before anything can be typed: later, an entry is a draft open in another window.
    static func recoverAtLaunch(into library: Library) {
        guard !recovered else { return }
        recovered = true
        recover(into: library)
    }

    static func recover(into library: Library) {
        for (id, e) in entries {
            let title = e.title.trimmingCharacters(in: .whitespacesAndNewlines)
            // One that can't be saved now is tried again next time.
            guard let made = library.addTodo(title, at: .inbox, fields: e.notes.isEmpty ? [:] : ["notes": .string(e.notes)]) else { continue }
            if !e.checklist.isEmpty { library.setChecklist(made, e.checklist) }
            entries[id] = nil
        }
    }
}
