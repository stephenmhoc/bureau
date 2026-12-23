import AppIntents
import BureauCore
import BureauKit
import CoreSpotlight
import Foundation

// What Siri, Shortcuts and Spotlight can do with Bureau. All of it works on the replica, so offline too.

/// A to-do, in Shortcuts and Spotlight.
struct TodoEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "To-Do", numericFormat: "\(placeholder: .int) to-dos")
    static let defaultQuery = TodoQuery()

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Notes") var notes: String
    /// The project, or else the area, it's in.
    @Property(title: "List") var list: String?
    @Property(title: "When") var when: Date?
    @Property(title: "Deadline") var deadline: Date?
    @Property(title: "Reminder") var reminder: Date?
    @Property(title: "Completed") var isCompleted: Bool
    @Property(title: "Tags") var tags: [String]

    init(_ t: Todo, in s: LibrarySnapshot, calendar: Calendar = .current) {
        id = t.id
        title = t.title.isEmpty ? "New To-Do" : t.title
        notes = t.notes
        list = s.project(s.projectID(of: t))?.title ?? s.area(t.area)?.title
        when = t.when?.date(calendar: calendar)
        deadline = t.deadline?.date(calendar: calendar)
        reminder = t.reminder
        isCompleted = t.isDone
        tags = t.tags
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: list.map { "\($0)" }, image: .init(systemName: isCompleted ? "checkmark.square" : "square"))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let a = defaultAttributeSet
        a.title = title
        a.displayName = title
        a.contentDescription = [list, notes.isEmpty ? nil : String(notes.prefix(300))].compactMap(\.self).joined(separator: "\n")
        a.keywords = tags
        // No due date: Spotlight would show a day as midnight.
        return a
    }
}

struct TodoQuery: EntityStringQuery, EntityPropertyQuery {
    typealias Test = @Sendable (TodoEntity) -> Bool

    nonisolated(unsafe) static let properties = QueryProperties {
        Property(\TodoEntity.$title) {
            ContainsComparator { text in { @Sendable in $0.title.localizedStandardContains(text) } }
            EqualToComparator { text in { @Sendable in $0.title.localizedCaseInsensitiveCompare(text) == .orderedSame } }
        }
        Property(\TodoEntity.$notes) {
            ContainsComparator { text in { @Sendable in $0.notes.localizedStandardContains(text) } }
        }
        Property(\TodoEntity.$list) {
            EqualToComparator { name in { @Sendable in ($0.list ?? "").localizedCaseInsensitiveCompare(name ?? "") == .orderedSame } }
        }
        Property(\TodoEntity.$when) {
            LessThanOrEqualToComparator { date in { @Sendable t in compare(t.when, date) { $0 <= $1 } } }
            GreaterThanOrEqualToComparator { date in { @Sendable t in compare(t.when, date) { $0 >= $1 } } }
        }
        Property(\TodoEntity.$deadline) {
            LessThanOrEqualToComparator { date in { @Sendable t in compare(t.deadline, date) { $0 <= $1 } } }
            GreaterThanOrEqualToComparator { date in { @Sendable t in compare(t.deadline, date) { $0 >= $1 } } }
        }
        Property(\TodoEntity.$isCompleted) {
            EqualToComparator { done in { @Sendable in $0.isCompleted == done } }
        }
    }

    nonisolated(unsafe) static let sortingOptions = SortingOptions {
        SortableBy(\TodoEntity.$title)
        SortableBy(\TodoEntity.$when)
        SortableBy(\TodoEntity.$deadline)
    }

    private static func compare(_ a: Date?, _ b: Date?, _ test: (Date, Date) -> Bool) -> Bool {
        guard let a, let b else { return false }
        return test(a, b)
    }

    func entities(for identifiers: [UUID]) async throws -> [TodoEntity] {
        try await MainActor.run {
            guard !Replica.isLocked() else { throw ReplicaFailure.locked }
            return try Replica.read { s in identifiers.compactMap { s.todo($0) }.map { TodoEntity($0, in: s) } }
        }
    }

    /// Open to-dos by any of their words, best first, as the app's search finds them.
    func entities(matching string: String) async throws -> [TodoEntity] {
        try await MainActor.run {
            guard !Replica.isLocked() else { throw ReplicaFailure.locked }
            guard let library = Replica.host?.currentLibrary() else { throw ReplicaFailure.notConnected }
            return library.search(string, limit: 30).filter(\.isOpen).map { TodoEntity($0, in: library.snapshot) }
        }
    }

    /// Today's, which are the likeliest to be completed.
    func suggestedEntities() async throws -> [TodoEntity] {
        try await MainActor.run {
            guard !Replica.isLocked() else { throw ReplicaFailure.locked }
            guard let library = Replica.host?.currentLibrary() else { throw ReplicaFailure.notConnected }
            return library.list(.today).allTodos.filter(\.isOpen).map { TodoEntity($0, in: library.snapshot) }
        }
    }

    func entities(matching comparators: [Test], mode: ComparatorMode, sortedBy: [EntityQuerySort<TodoEntity>], limit: Int?) async throws -> [TodoEntity] {
        var found = try await MainActor.run {
            guard !Replica.isLocked() else { throw ReplicaFailure.locked }
            return try Replica.read { s in s.todos.filter { $0.isOpen || $0.isDone }.map { TodoEntity($0, in: s) } }
        }
        if !comparators.isEmpty {
            found = found.filter { t in mode == .and ? comparators.allSatisfy { $0(t) } : comparators.contains { $0(t) } }
        }
        // The last sort is the least important, so it goes first.
        for sort in sortedBy.reversed() {
            let up = sort.order == .ascending
            switch sort.by {
            case \.$title: found.sort { $0.title.localizedStandardCompare($1.title) == (up ? .orderedAscending : .orderedDescending) }
            case \.$when: found.sort { Self.before($0.when, $1.when, up) }
            case \.$deadline: found.sort { Self.before($0.deadline, $1.deadline, up) }
            default: break
            }
        }
        return Array(found.prefix(limit ?? found.count))
    }

    /// To-dos without a date come last either way.
    private static func before(_ a: Date?, _ b: Date?, _ up: Bool) -> Bool {
        switch (a, b) {
        case let (a?, b?): up ? a < b : a > b
        case (_?, nil): true
        default: false
        }
    }
}

/// A note, in Shortcuts and Spotlight.
struct NoteEntity: IndexedEntity {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Note", numericFormat: "\(placeholder: .int) notes")
    static let defaultQuery = NoteQuery()

    let id: UUID
    @Property(title: "Title") var title: String
    @Property(title: "Text") var text: String
    /// The project, or else the area, it's in.
    @Property(title: "List") var list: String?
    @Property(title: "Edited") var edited: Date
    /// The text as it reads, without its Markdown, for Spotlight.
    var plain: String?
    private var tags: [String] = []
    /// Where a handwritten note was written, and whether anybody has read it.
    private var page: String?
    private var isUnread = false

    init(_ n: Note, in s: LibrarySnapshot, plain: String? = nil) {
        self.plain = plain
        tags = n.tags
        id = n.id
        title = n.displayTitle
        text = n.body
        list = s.project(n.project)?.title ?? s.area(n.area)?.title
        edited = n.editedAt
        if n.page != nil, let scan = n.scan {
            (page, isUnread) = (scan.place, n.isUnread)
            tags += ["handwritten", scan.document] + scan.folder
        }
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: (page ?? list).map { "\($0)" }, image: .init(systemName: page == nil ? "note.text" : "pencil"))
    }

    var attributeSet: CSSearchableItemAttributeSet {
        let a = defaultAttributeSet
        a.title = title
        a.displayName = title
        // A note Shortcuts gives to Spotlight hasn't been read yet.
        let words = plain ?? ""
        // A page nobody has read has no words, so it says which it is.
        a.contentDescription = isUnread ? page.map { $0 + ". Not transcribed yet." } : String(words.prefix(300)).replacing("\n", with: " ")
        a.textContent = words
        a.keywords = tags
        a.contentModificationDate = edited
        return a
    }
}

struct NoteQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [NoteEntity] {
        try await MainActor.run {
            guard !Replica.isLocked() else { throw ReplicaFailure.locked }
            return try Replica.read { s in identifiers.compactMap { s.note($0) }.map { NoteEntity($0, in: s) } }
        }
    }

    func entities(matching string: String) async throws -> [NoteEntity] { try await found { $0.searchNotes(string, limit: 30).filter { [.note, .handwritten].contains($0.kind) } } }

    /// The ones edited last.
    func suggestedEntities() async throws -> [NoteEntity] { try await found { Array($0.snapshot.notes(in: .notes).prefix(20)) } }

    private func found(_ notes: @escaping @MainActor (Library) -> [Note]) async throws -> [NoteEntity] {
        try await MainActor.run {
            guard !Replica.isLocked() else { throw ReplicaFailure.locked }
            guard let library = Replica.host?.currentLibrary() else { throw ReplicaFailure.notConnected }
            return notes(library).map { NoteEntity($0, in: library.snapshot) }
        }
    }
}

// MARK: Intents

enum WhenOption: String, AppEnum {
    case today, evening, tomorrow, anytime, someday

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "When"
    static let caseDisplayRepresentations: [WhenOption: DisplayRepresentation] = [
        .today: .init(title: "Today", image: .init(systemName: "star")),
        .evening: .init(title: "This Evening", image: .init(systemName: "moon")),
        .tomorrow: .init(title: "Tomorrow", image: .init(systemName: "sunrise")),
        .anytime: .init(title: "Anytime", image: .init(systemName: "menubar.rectangle")),
        .someday: .init(title: "Someday", image: .init(systemName: "archivebox")),
    ]

    func choice(today: Day, calendar: Calendar) -> WhenChoice {
        switch self {
        case .today: .day(today)
        case .evening: .day(today, evening: true)
        case .tomorrow: .day(today.adding(days: 1, calendar: calendar))
        case .anytime: .anytime
        case .someday: .someday
        }
    }
}

struct AddTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Add To-Do"
    static let description = IntentDescription("Adds a to-do. Write it as you would in Bureau: “Call Priya tomorrow 6pm”, with #Project, @tag or !friday for a deadline.",
                                               categoryName: "To-Dos")

    @Parameter(title: "To-Do", inputOptions: .init(capitalizationType: .sentences), requestValueDialog: "What’s the to-do?") var text: String
    @Parameter(title: "List", description: "Overrides a #Project in the text.") var list: ListEntity?
    @Parameter(title: "When", description: "Overrides a date in the text.") var when: WhenOption?
    @Parameter(title: "On Date", description: "A day, instead of When.", kind: .date) var date: Date?
    @Parameter(title: "Notes", inputOptions: .init(multiline: true)) var notes: String?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$text) to \(\.$list)") {
            \.$when
            \.$date
            \.$notes
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<TodoEntity> & ProvidesDialog {
        // It may come from anywhere: a page, a message, another app's shortcut.
        let text = Outside.clean(text, limit: Outside.longestText, lines: true), notes = Outside.clean(notes ?? "", limit: Outside.longestText, lines: true), list = list?.list, when = when, date = date
        guard !text.isEmpty else { throw $text.needsValueError("What’s the to-do?") }
        let (todo, place) = try await Replica.change { library in
            let calendar = library.calendar
            var new = NewTodo(line: text, in: library.snapshot, today: library.today, calendar: calendar)
            new.notes = notes
            if let list { new.list = list }
            if let date { new.when = .day(Day(date, calendar: calendar)) }
            else if let when { new.when = when.choice(today: library.today, calendar: calendar) }
            let id = try new.add(to: library)
            guard let t = library.snapshot.todo(id) else { throw ReplicaFailure.notSaved }
            let made = TodoEntity(t, in: library.snapshot)
            // The title is what was just said, but not the project's name, which may only have been guessed at.
            if Replica.isLocked() { made.list = nil }
            return (made, Replica.isLocked() ? nil : Self.place(of: t, in: library))
        }
        let answer: IntentDialog = if let place { "Added “\(todo.title)” to \(place)." } else { "Added “\(todo.title)”." }
        return .result(value: todo, dialog: answer)
    }

    /// Where it went, for Siri to say.
    @MainActor private static func place(of t: Todo, in library: Library) -> String {
        let s = library.snapshot
        let list = s.project(s.projectID(of: t))?.title ?? s.area(t.area)?.title
        let day = t.when.map { DayText.when($0, evening: t.evening, today: library.today, calendar: library.calendar) }
        return switch (list, day) {
        case let (list?, day?): "\(list), \(day)"
        case let (list?, nil): list
        case let (nil, day?): day
        case (nil, nil): t.isSomeday ? "Someday" : t.isAnytime ? "Anytime" : "Inbox"
        }
    }
}

struct CompleteTodoIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete To-Do"
    static let description = IntentDescription("Marks a to-do as completed.", categoryName: "To-Dos")
    /// It says the to-do's title, and Siri may be asked by whoever is near a locked phone.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?") var todo: TodoEntity

    static var parameterSummary: some ParameterSummary { Summary("Complete \(\.$todo)") }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let id = todo.id
        try await Replica.change { library in
            guard let t = library.snapshot.todo(id) else { throw ReplicaFailure.notFound }
            if !t.isDone { library.complete(id) }
        }
        return .result(dialog: "Completed “\(todo.title)”.")
    }
}

/// Also what opens a list found in Spotlight.
struct ShowListIntent: OpenIntent {
    static let title: LocalizedStringResource = "Show List"
    static let description = IntentDescription("Opens Bureau at a list.", categoryName: "Lists")
    /// Which one is asked by name, and Siri may be asked by whoever is near a locked phone.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "List", requestValueDialog: "Which list?") var target: ListEntity

    static var parameterSummary: some ParameterSummary { Summary("Show \(\.$target)") }

    func perform() async throws -> some IntentResult {
        let list = target.list
        await MainActor.run { AppRouter.shared.open(.list(list)) }
        return .result()
    }
}

/// What opens a to-do found in Spotlight.
struct ShowTodoIntent: OpenIntent {
    static let title: LocalizedStringResource = "Show To-Do"
    static let description = IntentDescription("Opens Bureau at a to-do.", categoryName: "To-Dos")
    /// Which one is asked by name.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "To-Do", requestValueDialog: "Which to-do?") var target: TodoEntity

    static var parameterSummary: some ParameterSummary { Summary("Show \(\.$target)") }

    func perform() async throws -> some IntentResult {
        let id = target.id
        await MainActor.run { AppRouter.shared.open(.record(id)) }
        return .result()
    }
}

/// What opens a note found in Spotlight.
struct ShowNoteIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Note"
    static let description = IntentDescription("Opens Bureau at a note.", categoryName: "Notes")
    /// Which one is asked by name.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Note", requestValueDialog: "Which note?") var target: NoteEntity

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    func perform() async throws -> some IntentResult {
        let id = target.id
        await MainActor.run { AppRouter.shared.open(.record(id)) }
        return .result()
    }
}

/// Makes a note without opening Bureau.
struct CreateNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Create Note"
    static let description = IntentDescription("Makes a note with a title and text. Without a title, the first line of the text is its title.", categoryName: "Notes")

    @Parameter(title: "Title", inputOptions: .init(capitalizationType: .sentences)) var name: String?
    @Parameter(title: "Text", inputOptions: .init(capitalizationType: .sentences, multiline: true), requestValueDialog: "What should the note say?") var text: String
    @Parameter(title: "List", description: "The project or area it goes in.", optionsProvider: PlaceOptions()) var list: ListEntity?

    static var parameterSummary: some ParameterSummary {
        Summary("Create a note with \(\.$text)") {
            \.$name
            \.$list
        }
    }

    /// The lists a note can be in.
    struct PlaceOptions: DynamicOptionsProvider {
        func results() async throws -> [ListEntity] {
            try await MainActor.run { try Replica.isLocked() ? [] : Replica.read { s in ListEntity.all(in: s).filter { NotePlace($0.list) != NotePlace() } } }
        }
    }

    func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> & ProvidesDialog {
        let new = NewNote(capture: NoteCapture(title: name, text: text), place: NotePlace(list?.list ?? .notes))
        guard !new.isEmpty else { throw $text.needsValueError("What should the note say?") }
        let note = try await Replica.change { library in
            let id = try new.add(to: library)
            guard let n = library.snapshot.note(id) else { throw ReplicaFailure.notSaved }
            let made = NoteEntity(n, in: library.snapshot)
            if Replica.isLocked() { made.list = nil }
            return made
        }
        return .result(value: note, dialog: "Created “\(note.title)”.")
    }
}

struct AddToNoteIntent: AppIntent {
    static let title: LocalizedStringResource = "Add to Note"
    static let description = IntentDescription("Adds text at the end of a note.", categoryName: "Notes")
    /// It says the note's title, and changes what's there.
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Text", inputOptions: .init(capitalizationType: .sentences, multiline: true), requestValueDialog: "What should I add?") var text: String
    @Parameter(title: "Note", requestValueDialog: "Which note?") var note: NoteEntity

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$text) to \(\.$note)") }

    func perform() async throws -> some IntentResult & ReturnsValue<NoteEntity> & ProvidesDialog {
        let new = NewNote(capture: NoteCapture(adding: text), target: note.id)
        guard !new.isEmpty else { throw $text.needsValueError("What should I add?") }
        let changed = try await Replica.change { library in
            let id = try new.add(to: library)
            guard let n = library.snapshot.note(id) else { throw ReplicaFailure.notFound }
            return NoteEntity(n, in: library.snapshot)
        }
        return .result(value: changed, dialog: "Added to “\(changed.title)”.")
    }
}

/// A project or area in Spotlight. The built-in lists are in the app's shortcuts already.
extension ListEntity: IndexedEntity {
    nonisolated var attributeSet: CSSearchableItemAttributeSet {
        let a = defaultAttributeSet
        a.title = name
        a.displayName = name
        a.contentDescription = area
        return a
    }
}

struct BureauShortcuts: AppShortcutsProvider {
    static let shortcutTileColor: ShortcutTileColor = .blue

    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddTodoIntent(), phrases: [
            "Add a to-do in \(.applicationName)", "Add a to-do to \(.applicationName)", "Add to \(.applicationName)",
            "New to-do in \(.applicationName)", "Remind me in \(.applicationName)", "Add a task to \(.applicationName)",
        ], shortTitle: "Add To-Do", systemImageName: "plus.square")
        AppShortcut(intent: ShowListIntent(), phrases: [
            "Show \(\.$target) in \(.applicationName)", "Open \(\.$target) in \(.applicationName)", "Show a list in \(.applicationName)",
        ], shortTitle: "Show List", systemImageName: "star")
        AppShortcut(intent: CompleteTodoIntent(), phrases: [
            "Complete a to-do in \(.applicationName)", "Check off a to-do in \(.applicationName)", "Finish a to-do in \(.applicationName)",
        ], shortTitle: "Complete To-Do", systemImageName: "checkmark.square")
        AppShortcut(intent: NewTodoIntent(), phrases: ["Write a to-do in \(.applicationName)"], shortTitle: "New To-Do", systemImageName: "square.and.pencil")
        AppShortcut(intent: NewNoteIntent(), phrases: [
            "New note in \(.applicationName)", "Write a note in \(.applicationName)",
        ], shortTitle: "New Note", systemImageName: "note.text")
        AppShortcut(intent: CreateNoteIntent(), phrases: [
            "Create a note in \(.applicationName)", "Make a note in \(.applicationName)", "Take a note in \(.applicationName)",
        ], shortTitle: "Create Note", systemImageName: "note.text.badge.plus")
        AppShortcut(intent: AddToNoteIntent(), phrases: [
            "Add to a note in \(.applicationName)", "Add to my note in \(.applicationName)",
        ], shortTitle: "Add to Note", systemImageName: "text.append")
        AppShortcut(intent: ShowNoteIntent(), phrases: [
            "Open a note in \(.applicationName)", "Open my note in \(.applicationName)", "Show a note in \(.applicationName)",
        ], shortTitle: "Open Note", systemImageName: "doc.text")
    }
}
