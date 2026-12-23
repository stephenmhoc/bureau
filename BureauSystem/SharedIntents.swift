import AppIntents
import BureauKit
import Foundation

/// Checks a to-do off in a widget, or unchecks it.
///
/// It runs in the app, which iOS wakes for it, rather than in the widget: the app also takes back the to-do's reminder,
/// updates the badge and Spotlight, and syncs. (iOS 27 lets an intent ask for that. On iOS 26 `LiveActivityIntent` is
/// what does it.) If it ever runs in the widget, `Replica` makes the same change from there.
struct SetTodoDone: LiveActivityIntent {
    static let title: LocalizedStringResource = "Complete To-Do in Widget"
    static let isDiscoverable = false
    /// Today View and StandBy show widgets on a locked phone too.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication
    @available(iOS 27, *) static var allowedExecutionTargets: IntentExecutionTargets { .main }

    @Parameter(title: "To-Do") var todo: String
    @Parameter(title: "Done") var done: Bool

    init() {}
    init(_ id: UUID, done: Bool) {
        todo = id.uuidString
        self.done = done
    }

    func perform() async throws -> some IntentResult {
        guard let id = UUID(uuidString: todo) else { return .result() }
        let done = done
        try await Replica.change { library in
            guard let t = library.snapshot.todo(id), t.isDone != done else { return }
            done ? library.complete(id) : library.reopen(id)
        }
        return .result()
    }
}

/// Opens Bureau on a new to-do, for the Control Center and Lock Screen control and the Action button.
struct NewTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "New To-Do"
    static let description = IntentDescription("Opens Bureau ready to type a new to-do.")
    static let supportedModes: IntentModes = .foreground(.immediate)

    func perform() async throws -> some IntentResult {
        await MainActor.run { AppRouter.shared.open(.add(title: "", notes: "", list: nil)) }
        return .result()
    }
}

/// Opens Bureau on a new note, from the same places.
struct NewNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "New Note"
    static let description = IntentDescription("Opens Bureau ready to write a new note.", categoryName: "Notes")
    static let supportedModes: IntentModes = .foreground(.immediate)

    func perform() async throws -> some IntentResult {
        await MainActor.run { AppRouter.shared.open(.newNote) }
        return .result()
    }
}

/// Which list a widget shows.
struct ListWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose List"
    static let description = IntentDescription("Shows one of your lists.")

    @Parameter(title: "List") var list: ListEntity?
}
