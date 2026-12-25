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
    @ObservationIgnored var delay: Duration = .milliseconds(600)
    /// What the server has.
    @ObservationIgnored private var saved: (permissions: Set<Permission>, scope: Scope)?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var inFlight = 0

    /// nil for one with a mix of its own.
    var step: AgentAccess? { AgentAccess(permissions) }
    var readsJournal: Bool { permissions.contains(.readJournal) && (scope.everything || scope.journal) }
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

    func choose(_ step: AgentAccess) {
        guard step != self.step else { return }
        permissions = step.permissions(journal: permissions.contains(.readJournal))
        changed()
    }

    func setJournal(_ on: Bool) {
        if on { permissions.insert(.readJournal) } else { permissions.remove(.readJournal) }
        fitJournal()
        changed()
    }

    func choose(_ new: Scope) {
        guard new != scope else { return }
        scope = new
        fitJournal()
        changed()
    }

    /// Leaving the lists with none chosen: as it was.
    func leaveLists() {
        guard isMissingLists else { return }
        scope = saved?.scope ?? .all
        fitJournal()
    }

    /// The journal is a list of its own to a scope with only some.
    private func fitJournal() { if !scope.everything { scope.journal = !permissions.isDisjoint(with: [.readJournal, .writeJournal]) } }

    private func changed() {
        error = nil
        waiting?.cancel()
        waiting = nil
        guard send != nil, !isMissingLists else { return }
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
