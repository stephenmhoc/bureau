import AppKit
import BureauCore
import BureauKit
import SwiftUI

/// Where links into Bureau go: from a note, and from other apps, any of which can open one.
@MainActor
enum OpenedLinks {
    /// The scheme this build answers to. Only the installed app has `bureau`; one built here has its own, so links in other
    /// apps never open the wrong one.
    static let scheme: String? = {
        let types = Bundle.main.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]]
        return types?.lazy.compactMap { ($0["CFBundleURLSchemes"] as? [String])?.first { !$0.isEmpty } }.first
    }()

    /// Set by the app, whose scenes these are.
    static var openNote: (UUID) -> Void = { _ in }
    static var openList: (ListID) -> Void = { _ in }
    static var openMain: () -> Void = {}
    static var openSettings: () -> Void = {}

    static func read(_ url: URL) -> AppLink? {
        guard let scheme, url.scheme?.lowercased() == scheme.lowercased(), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        parts.scheme = "bureau"
        return parts.url.flatMap(AppLink.init)
    }

    /// A link from outside only shows something. One that would connect Bureau to a server is put in
    /// Settings, where nothing happens until I say so there.
    static func open(_ url: URL, _ app: AppModel) {
        switch read(url) {
        case .route(.add), nil: return
        case .route(let route):
            guard let library = app.library else { return }
            if let why = library.problem(route) { return tell("That Link Can’t Be Opened", why) }
            app.run({ $0.follow(route) }, openWindow: openMain)
        case .setup(let link):
            if case .failed = app.state { return }
            if app.connection != nil, app.syncStatus.phase != .unauthorized {
                return tell("Bureau Is Already Connected", "The setup link you opened wasn’t used. To use it, first disconnect in Settings › Sync, keeping the copy here if changes are still waiting.")
            }
            // It would wait out of sight, and turn up in the field later.
            if app.registration != nil { return tell("Bureau Is Already Being Set Up", "The setup link you opened wasn’t used. To use it, first cancel the one that’s waiting in Settings › Sync.") }
            app.pendingSetupLink = link
            openSettings()
        }
    }

    /// Set by tests, which can't answer an alert.
    static var tell: (_ title: String, _ message: String) -> Void = { title, message in
        let alert = NSAlert()
        (alert.messageText, alert.informativeText) = (title, message)
        NSApp.activate()
        alert.runModal()
    }

    /// Opens something in a window of its own. A to-do has none, so it's shown in its list.
    static func inNewWindow(_ route: AppRoute, _ library: Library, otherwise show: () -> Void) {
        let s = library.snapshot
        switch route {
        case .list(let list): openList(list)
        case .record(let id) where s.note(id) != nil: openNote(id)
        case .record(let id) where s.project(id) != nil: openList(.project(id))
        case .record(let id) where s.area(id) != nil: openList(.area(id))
        case .record(let id) where s.folder(id) != nil: openList(.folder(id))
        default: show()
        }
    }
}

extension WindowModel {
    /// Shows what a link goes to in this window.
    func follow(_ route: AppRoute) {
        let s = library.snapshot
        switch route {
        case .list(let list): go(to: list)
        case .record(let id):
            if s.note(id) != nil { openNoteOverList(id) }
            else if s.todo(id) != nil { reveal(id) }
            else if s.project(id) != nil { go(to: .project(id)) }
            else if s.area(id) != nil { go(to: .area(id)) }
            else if s.folder(id) != nil { go(to: .folder(id)) }
        case .newNote: newNote()
        case .add: break
        }
    }
}

extension NoteEditor {
    /// In a window with only the note, another note opens in one of its own, and anything else in the main window.
    func followsLinks(inMain: @escaping (@escaping (WindowModel) -> Void) -> Void) {
        onFollow = { [library] route, _ in OpenedLinks.inNewWindow(route, library) { inMain { $0.follow(route) } } }
    }
}
