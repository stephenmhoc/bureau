import BureauKit
import SwiftUI

/// Takes a window where something outside it asked to go: a link, a widget, Siri, Spotlight or a tapped reminder. The
/// window in front answers, once.
struct RouteHandler: ViewModifier {
    let model: ScreenModel
    /// The window has gone back to the list it last showed, which would otherwise replace where this goes.
    let isRestored: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var phase
    private let router = AppRouter.shared

    func body(content: Content) -> some View {
        content
            .onChange(of: router.pending, initial: true) { go() }
            .onChange(of: app.reminders.revealing, initial: true) { go() }
            .onChange(of: phase) { go() }
            .onChange(of: isRestored) { go() }
    }

    private func go() {
        guard isRestored, phase == .active else { return }
        if router.pending != nil, let route = router.take() { model.follow(route) }
        if app.reminders.revealing != nil, let id = app.reminders.takeReveal() { model.follow(.record(id)) }
    }
}

extension ScreenModel {
    /// - Parameter inNote: from a link in the open note, which another note opens over.
    func follow(_ route: AppRoute, inNote: Bool = false) {
        let s = library.snapshot
        switch route {
        case .record(let id), .list(.project(let id)), .list(.area(let id)):
            if s.title(of: id) == nil { missingLink = library.missing(id); return }
            if inNote, s.note(id) != nil { return openLinked(id) }
        default: break
        }
        // Whatever was open over the lists would hide where this goes.
        editor = nil
        noteRequest = nil
        isSearching = false
        switch route {
        case .list(let list):
            if exists(list) { go(to: list) }
        case .record(let id):
            if s.todo(id) != nil { reveal(id) }
            else if s.note(id) != nil { reveal(note: id) }
            else if s.project(id) != nil { go(to: .project(id)) }
            else if s.area(id) != nil { go(to: .area(id)) }
        case .newNote:
            go(to: .notes)
            newNote()
        case .add(let title, let notes, let list):
            if let list, exists(list) { go(to: list) }
            newTodo()
            // Not into one that's still there because it couldn't be saved.
            if let draft, draft.isEmpty { draft.fill(title: title, notes: notes) }
        }
    }

    private func exists(_ list: ListID) -> Bool {
        switch list {
        case .project(let id): library.snapshot.project(id) != nil
        case .area(let id): library.snapshot.area(id) != nil
        default: true
        }
    }
}

extension AppModel {
    /// A `bureau://` link, from anywhere. See `AppLink` for what each may do.
    func open(_ url: URL) {
        switch AppLink(url) {
        case .route(let route): AppRouter.shared.open(route)
        case .setup(let link):
            // Nothing could ask about it, and it shouldn't turn up later.
            if case .failed = state { return }
            pendingSetupLink = link
        case nil: break
        }
    }
}
