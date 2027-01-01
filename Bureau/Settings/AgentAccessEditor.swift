import BureauCore
import BureauKit
import Foundation
import Observation

/// What an agent may do and see, as it's being chosen. For one that exists each choice is sent shortly after, a few
/// quick ones together; for a new one they wait for its key.
@MainActor
@Observable
final class AgentAccessEditor {
    private(set) var access = AgentAccess.standard
    var scope: Scope { access.scope }
    private(set) var error: String?
    /// What it may do goes into its key, so it can't change while that's being made.
    var isMakingKey = false
    /// nil while there's no agent to change.
    @ObservationIgnored var send: ((AgentAccess) async throws -> Void)?
    /// Told why a choice didn't get through.
    @ObservationIgnored var failed: ((String) -> Void)?
    /// Told of each choice for one there is no key for yet, which has nowhere to be sent.
    @ObservationIgnored var kept: ((AgentAccess) -> Void)?
    @ObservationIgnored var delay: Duration = .milliseconds(600)
    /// What the server has.
    @ObservationIgnored private var saved: AgentAccess?
    /// What the server said while a change was on its way.
    @ObservationIgnored private var heard: AgentAccess?
    /// What was kept for one the server doesn't have yet.
    @ObservationIgnored private var draft: Scope?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    @ObservationIgnored private var sending: Task<Void, Never>?
    @ObservationIgnored private var inFlight = 0

    /// "Only some lists" with none chosen yet, which would shut it out: it keeps what it had until there's one.
    var isMissingLists: Bool { !scope.everything && scope.areas.isEmpty && scope.projects.isEmpty && !scope.unfiled }

    /// Takes in what the server says, unless I've changed something it hasn't had yet.
    func follow(_ a: AgentInfo) {
        let new = AgentAccess(a.permissions, a.scope)
        guard waiting == nil, inFlight == 0 else { return heard = new }
        // Choosing lists has begun.
        if saved == new, isMissingLists { return }
        saved = new
        if access != new { access = new }
    }

    /// As I'd left it before there was a key.
    func resume(_ kept: AgentAccess) {
        guard send == nil, saved == nil else { return }
        (access, draft) = (kept, kept.scope)
    }

    func set(_ what: AgentMay, _ on: Bool) {
        edit { $0.set(what, on) }
    }

    func edit(_ body: (inout AgentAccess) -> Void) {
        var new = access
        body(&new)
        guard new != access else { return }
        access = new
        changed()
    }

    func choose(_ new: Scope) {
        guard new != scope else { return }
        access.choose(new)
        changed()
    }

    /// Leaving the lists with none chosen: as it was.
    func leaveLists() {
        guard isMissingLists else { return }
        access.choose(saved?.scope ?? draft ?? .all)
        // What else I'd just chosen was waiting with the lists.
        if saved.map({ $0 != access }) ?? (draft != nil) { changed() }
    }

    private func changed() {
        error = nil
        waiting?.cancel()
        waiting = nil
        guard !isMissingLists else { return }
        guard send != nil else {
            draft = scope
            kept?(access)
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
        let previous = sending, new = access
        inFlight += 1
        sending = Task {
            defer { inFlight -= 1 }
            await previous?.value
            heard = nil
            do {
                try await send(new)
                saved = new
                // Changed on another device meanwhile.
                if let heard, waiting == nil, inFlight == 1 { (saved, access) = (heard, heard) }
            } catch {
                let why = DeviceAdmin.describe(error)
                self.error = why
                failed?(why)
                // Nothing on screen may say it can do less than it can.
                if waiting == nil, let saved, access == new { access = saved }
            }
        }
    }

    /// Once everything has been sent. Whether the server took it.
    @discardableResult
    func settle() async -> Bool {
        flush()
        guard inFlight > 0 else { return true }
        await sending?.value
        return error == nil
    }
}
