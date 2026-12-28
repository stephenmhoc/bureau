import BureauCore
import BureauKit
import Foundation
import Observation

/// What an agent may do and see, as it's being chosen. For one that exists each choice is sent shortly after, a few
/// quick ones together; for a new one they wait for its key.
@MainActor
@Observable
final class AgentAccessEditor {
    private(set) var permissions = AgentAccess.help.permissions(journal: false)
    private(set) var scope = Scope.all
    private(set) var error: String?
    /// nil while there's no agent to change.
    @ObservationIgnored var send: ((Set<Permission>, Scope) async throws -> Void)?
    /// Told why a choice didn't get through.
    @ObservationIgnored var failed: ((String) -> Void)?
    /// Told of each choice for one there is no key for yet, which has nowhere to be sent.
    @ObservationIgnored var kept: ((AgentDrafts.Draft) -> Void)?
    @ObservationIgnored var delay: Duration = .milliseconds(600)
    /// What the server has.
    @ObservationIgnored private var saved: (permissions: Set<Permission>, scope: Scope)?
    /// What was kept for one the server doesn't have yet.
    @ObservationIgnored private var draft: Scope?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var inFlight = 0

    /// nil for one with a mix of its own.
    var step: AgentAccess? { AgentAccess(permissions) }
    var readsJournal: Bool { may(.readJournal) }
    /// Adding entries of its own, and changing those. Never anyone else's.
    var writesJournal: Bool { may(.writeJournal) }
    private func may(_ p: Permission) -> Bool { permissions.contains(p) && (scope.everything || scope.journal) }
    /// "Only some lists" with none chosen yet, which would shut it out: it keeps what it had until there's one.
    var isMissingLists: Bool { !scope.everything && scope.areas.isEmpty && scope.projects.isEmpty && !scope.unfiled }

    /// Takes in what the server says, unless I've changed something it hasn't had yet.
    func follow(_ a: AgentInfo) {
        let new = (permissions: Set(a.permissions), scope: a.scope)
        guard waiting == nil, inFlight == 0 else { return }
        // Choosing lists has begun.
        if let saved, saved == new, isMissingLists { return }
        saved = new
        if permissions != new.permissions { permissions = new.permissions }
        if scope != new.scope { scope = new.scope }
    }

    /// As I'd left it before there was a key.
    func resume(_ draft: AgentDrafts.Draft) {
        guard send == nil, saved == nil else { return }
        (permissions, scope, self.draft) = (draft.permissions, draft.scope, draft.scope)
    }

    func choose(_ step: AgentAccess) {
        guard step != self.step else { return }
        if !scope.everything, !scope.journal { permissions.subtract(AgentAccess.journal) }
        permissions = step.permissions(keepingJournalOf: permissions)
        changed()
    }

    func setJournal(_ p: Permission, _ on: Bool) {
        // Out of its reach until now, the other mustn't come on with this one.
        if !scope.everything, !scope.journal { permissions.subtract(AgentAccess.journal) }
        if on { permissions.insert(p) } else { permissions.remove(p) }
        fitJournal()
        changed()
    }

    func choose(_ new: Scope) {
        guard new != scope else { return }
        // With only some lists and no journal, it mustn't come on with a list.
        if !scope.everything, !scope.journal { permissions.subtract(AgentAccess.journal) }
        scope = new
        fitJournal()
        changed()
    }

    /// Leaving the lists with none chosen: as it was.
    func leaveLists() {
        guard isMissingLists else { return }
        scope = saved?.scope ?? draft ?? .all
        fitJournal()
        // What else I'd just chosen was waiting with the lists.
        if let saved, saved != (permissions, scope) { changed() } else if saved == nil, draft != nil { changed() }
    }

    /// The journal is a list of its own to a scope with only some.
    private func fitJournal() { if !scope.everything { scope.journal = !permissions.isDisjoint(with: AgentAccess.journal) } }

    private func changed() {
        error = nil
        waiting?.cancel()
        waiting = nil
        guard !isMissingLists else { return }
        guard send != nil else {
            draft = scope
            kept?(.init(permissions: permissions, scope: scope))
            return
        }
        let delay = delay
        waiting = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            flush()
        }
    }

    /// Sends what's waiting now, as when the page is left.
    func flush() {
        guard waiting != nil, let send else { return }
        waiting?.cancel()
        waiting = nil
        let previous = sending, new = (permissions: permissions, scope: scope)
        inFlight += 1
        sending = Task {
            defer { inFlight -= 1 }
            await previous?.value
            do {
                try await send(new.permissions, new.scope)
                saved = new
            } catch {
                let why = DeviceAdmin.describe(error)
                self.error = why
                failed?(why)
                // Nothing on screen may say it can do less than it can.
                if waiting == nil, let saved, permissions == new.permissions, scope == new.scope { (permissions, scope) = saved }
            }
        }
    }

    /// Once everything has been sent.
    func settle() async { flush(); await sending?.value }
}
