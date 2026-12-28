import BureauCore
import Foundation
import Observation

/// Agents being set up that have no key yet: what each is to be allowed. The server knows nothing of one until its key
/// is made, so this device keeps it, or going to another page to look something up would lose what I'd chosen.
@MainActor
@Observable
final class AgentDrafts {
    static let shared = AgentDrafts(defaults: UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard)

    struct Draft: Codable, Equatable {
        var permissions: Set<Permission>, scope: Scope
    }

    private struct Saved: Codable {
        /// Lists are known by their ids, which mean nothing in another server's library.
        var server: String
        /// nil: named, with nothing chosen for it yet.
        var drafts: [String: Draft?]
    }

    private static let key = "agentDrafts"
    @ObservationIgnored private let defaults: UserDefaults?
    private var saved: Saved?

    init(defaults: UserDefaults?) {
        self.defaults = defaults
        saved = defaults?.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }
    }

    /// Those I've named or chosen something for.
    var names: [String] { saved?.drafts.keys.sorted() ?? [] }

    subscript(_ name: String) -> Draft? { (saved?.drafts[name]).flatMap(\.self) }

    /// What was kept for another server isn't about this one.
    func use(server: String) {
        if saved?.server != server { saved = Saved(server: server, drafts: [:]); write() }
    }

    func add(_ name: String) { if saved?.drafts[name] == nil { keep(name, nil) } }

    func keep(_ name: String, _ draft: Draft?) {
        if saved == nil { saved = Saved(server: "", drafts: [:]) }
        saved?.drafts.updateValue(draft, forKey: name)
        write()
    }

    /// The server has these now.
    func drop(_ names: some Sequence<String>) {
        let gone = names.filter { saved?.drafts.keys.contains($0) == true }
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
