import BureauClient
import BureauCore
import BureauKit
import Foundation
import Observation

/// What agents are called where I see them: the server's `claude-code` is Claude Code.
enum AgentTitle {
    static func of(_ name: String) -> String {
        if let kind = AgentKind(rawValue: name), kind != .other { return kind.title }
        // Already a title, as in sample data, or in letters that have no capitals.
        return name.split(separator: "-").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// The agents a to-do can be given to. Only the server knows, and only a device with the whole library may ask, so
/// their names (never their keys) are kept from the last time it said. A device it won't tell goes by whom to-dos
/// were given to before.
@MainActor
@Observable
final class AgentRoster {
    static let shared = AgentRoster(store: UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard)
    private static let key = "agentNames"

    private var known: [String]?
    @ObservationIgnored private let store: UserDefaults?
    @ObservationIgnored private var asked: Date?

    init(store: UserDefaults?) {
        self.store = store
        known = store?.stringArray(forKey: Self.key)
    }

    func names(in s: LibrarySnapshot) -> [String] {
        known ?? Set(s.todos.flatMap { [$0.assignee, $0.completedBy?.agentName] }.compactMap(\.self)).sorted()
    }

    func learn(_ list: DeviceListResponse) {
        let kinds = AgentKind.allCases
        // One that's paused, has no key, or may only look couldn't do anything with it.
        let names = list.agents.filter { !$0.paused && $0.keys > 0 && !Permission.workOnTodos.isDisjoint(with: $0.permissions) }
            .sorted { a, b in
                let (x, y) = (kinds.firstIndex(of: a.setupKind)!, kinds.firstIndex(of: b.setupKind)!)
                return x != y ? x < y : a.name < b.name
            }.map(\.name)
        guard names != known else { return }
        known = names
        store?.set(names, forKey: Self.key)
    }

    /// Asks the server now and then. Without an answer, what's known stays.
    func refresh(_ app: AppModel) async {
        if case .notConnected = app.state { return forget() }
        guard app.connection != nil, asked.map({ $0.timeIntervalSinceNow < -600 }) ?? true else { return }
        asked = .now
        if let list = try? await app.adminClient().devices() { learn(list) }
    }

    func forget() {
        (known, asked) = (nil, nil)
        store?.removeObject(forKey: Self.key)
        AgentReplies.forget()
    }
}

extension AgentInfo {
    var setupKind: AgentKind { AgentKind(kind: kind, name: name) }
    var title: String { AgentTitle.of(name) }
}

/// Answers typed and not sent yet, so closing a card, or iOS closing the app, doesn't lose one.
@MainActor
enum AgentReplies {
    static var store: UserDefaults? = UserDefaults.standard.bool(forKey: "BureauSampleData") ? nil : .standard
    private static let key = "agentReplies"

    static subscript(id: UUID) -> String {
        get { all[id.uuidString] ?? "" }
        set {
            var all = all
            all[id.uuidString] = newValue.isEmpty ? nil : newValue
            if all.isEmpty { forget() } else { store?.set(all, forKey: key) }
        }
    }

    private static var all: [String: String] { store?.dictionary(forKey: key) as? [String: String] ?? [:] }
    static func forget() { store?.removeObject(forKey: key) }
}
