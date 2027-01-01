import BureauClient
import BureauCore
import BureauKit
import Foundation
import Observation
import SwiftUI

/// The agents a to-do can be given to. Only the server knows them, and it tells only a device with the whole library, so
/// what it said last is kept for when it can't be asked: names and what each may see, never a key.
@MainActor
@Observable
final class AgentRoster {
    static let shared = AgentRoster(defaults: UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard)

    struct Agent: Codable, Hashable, Identifiable {
        var name: String
        /// nil when the server didn't say.
        var scope: Scope?
        var id: String { name }
    }

    private struct Saved: Codable {
        var server: String, device: String, agents: [Agent]
    }

    private static let key = "agentRoster"
    /// As the server listed them. nil: it hasn't, to this device.
    private var listed: [Agent]?
    /// Those that have worked in this library, for a device that may not ask.
    private var seen: [Agent] = []
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private var connection: (server: String, device: String)?
    @ObservationIgnored private var asked: Date?

    init(defaults: UserDefaults?) { self.defaults = defaults }

    var agents: [Agent] { listed ?? seen }
    /// Until the server has said, each sync may bring more.
    var isListed: Bool { listed != nil }

    /// Known to the server's list, and not on it as one that could go on with a to-do.
    func isAway(_ name: String) -> Bool { listed.map { !$0.contains { $0.name == name } } ?? false }

    /// Asks again, though not more than every few minutes however many windows want it.
    func refresh(_ app: AppModel) async {
        #if DEBUG
        if app.connection == nil, app.hasDevices { return take(SampleData.devices.agents) }
        #endif
        guard let c = app.connection else { return }
        use(server: c.serverURL.absoluteString, device: c.deviceName)
        if let library = app.library, listed == nil { seen = Self.seen(in: library.snapshot) }
        guard asked.map({ Date().timeIntervalSince($0) > 240 }) ?? true else { return }
        asked = Date()
        do {
            let list = try await app.adminClient().devices()
            if app.connection?.token == c.token {
                take(list.agents)
                // Set up on another device meanwhile.
                AgentDrafts.shared.drop(list.agents.map(\.name))
            }
        } catch SealedClient.Failure.server {
            // Told no, so there's no use in asking again soon.
        } catch { if app.connection?.token == c.token { asked = nil } }
    }

    /// What was kept for another server isn't about this one.
    func use(server: String, device: String) {
        if let connection, connection == (server, device) { return }
        connection = (server, device)
        (listed, seen, asked) = (nil, [], nil)
        guard let data = defaults?.data(forKey: Self.key), let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.server == server, saved.device == device else { return }
        listed = saved.agents
    }

    /// Only those that could do a to-do: not paused, with a key that works, and allowed to complete one.
    func take(_ all: [AgentInfo]) {
        let agents = all.filter { !$0.paused && $0.hasWayIn && $0.permissions.contains(.complete(.own)) && $0.permissions.contains(.read(.todos, .own)) }
            .map { Agent(name: $0.name, scope: $0.scope) }.sorted { $0.name < $1.name }
        guard agents != listed else { return }
        listed = agents
        guard let connection, let data = try? JSONEncoder().encode(Saved(server: connection.server, device: connection.device, agents: agents)) else { return }
        defaults?.set(data, forKey: Self.key)
    }

    /// With the rest of this Mac's copy, when it's erased.
    func forget() {
        (listed, seen, connection, asked) = (nil, [], nil, nil)
        defaults?.removeObject(forKey: Self.key)
    }

    private static func seen(in s: LibrarySnapshot) -> [Agent] {
        var names = Set(s.todos.flatMap { [$0.assignee, $0.agentName, $0.completedBy?.agentName] }.compactMap(\.self))
        names.formUnion(s.notes.compactMap(\.agentName))
        // Nightly writes the journal, and does no to-dos.
        return names.filter { $0.lowercased() != "nightly" }.sorted().map { Agent(name: $0, scope: nil) }
    }
}

extension AgentRoster.Agent {
    /// Whether it would find these to-dos at all, once they're its own.
    func sees(_ todos: [Todo], in s: LibrarySnapshot) -> Bool {
        guard let scope else { return true }
        return todos.allSatisfy { scope.contains(.init(area: s.areaID(of: $0), project: s.projectID(of: $0))) }
    }
}

/// Asks now and then while a window is open, and after each sync until the server has said.
struct KeepsAgentRoster: ViewModifier {
    let app: AppModel

    func body(content: Content) -> some View {
        content
        .task(id: app.connection?.token) {
            while !Task.isCancelled {
                await AgentRoster.shared.refresh(app)
                try? await Task.sleep(for: .seconds(600))
            }
        }
        .onChange(of: app.syncStatus.lastSynced) {
            if !AgentRoster.shared.isListed { Task { await AgentRoster.shared.refresh(app) } }
        }
    }
}
