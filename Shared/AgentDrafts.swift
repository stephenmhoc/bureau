import BureauCore
import BureauKit
import Foundation
import Observation

/// Agents I've named that have no key yet: where each is to run and what it's to be allowed. The server knows nothing of
/// one until its key is made, so this device keeps it, or going to another page would lose what I'd chosen.
@MainActor
@Observable
final class AgentDrafts {
    static let shared = AgentDrafts(defaults: UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard)

    struct Draft: Codable, Equatable {
        var place: AgentPlace, access = AgentAccess.standard
    }

    private struct Saved: Codable {
        /// Lists are known by their ids, which mean nothing in another server's library.
        var server: String
        var drafts: [String: Draft]
    }

    private static let key = "newAgents"
    @ObservationIgnored private let defaults: UserDefaults?
    private var saved: Saved?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        // From when there was a page for each kind of agent (0.5.2).
        defaults?.removeObject(forKey: "agentDrafts")
        saved = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    var names: [String] { saved?.drafts.keys.sorted() ?? [] }

    subscript(_ name: String) -> Draft? { saved?.drafts[name] }

    /// What was kept for another server isn't about this one.
    func use(server: String) {
        if saved?.server != server { saved = Saved(server: server, drafts: [:]); write() }
    }

    /// Naming one again keeps what it has.
    func add(_ name: String, _ place: AgentPlace) { if self[name] == nil { keep(name, Draft(place: place)) } }

    func keep(_ name: String, _ draft: Draft) {
        if saved == nil { saved = Saved(server: "", drafts: [:]) }
        saved?.drafts[name] = draft
        write()
    }

    /// The server has these now, or I don't want them after all.
    func drop(_ names: some Sequence<String>) {
        let gone = names.filter { self[$0] != nil }
        guard !gone.isEmpty else { return }
        for name in gone { saved?.drafts.removeValue(forKey: name) }
        write()
    }

    func forget() {
        saved = nil
        defaults?.removeObject(forKey: Self.key)
    }

    private func write() { if let data = try? JSONEncoder().encode(saved) { defaults?.set(data, forKey: Self.key) } }
}
