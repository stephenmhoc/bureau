import BureauCore
import Crypto
import Foundation

/// What a notification says about a to-do an agent has: that it asks something, needs me, or has done what I gave it. The
/// app makes these from its library, and the notification extension from the one to-do it fetches, in the same words.
public struct AgentNews: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case asks(String), needsMe, done }

    public var todo: UUID
    public var agent: String
    /// The to-do's.
    public var title: String
    public var kind: Kind
    /// Another question about the same to-do is other news. It holds none of its words, since it's kept in the open.
    public var key: String

    /// nil when there's nothing to say about it any more.
    public init?(_ t: Todo) {
        let says: (agent: String, kind: Kind, key: String)
        if t.isOpen, t.needsMe {
            if let question = t.question, t.reply == nil, let agent = t.worker {
                says = (agent, .asks(question), SHA256.hash(data: Data(question.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined())
            } else if let agent = t.worker ?? t.agentName { says = (agent, .needsMe, "needs-you") } else { return nil }
        } else if t.state == .completed, let agent = t.completedBy?.agentName, agent == t.assignee {
            says = (agent, .done, "done \(t.completedAt.map { Int($0.timeIntervalSince1970) } ?? 0)")
        } else { return nil }
        (todo, title) = (t.id, t.title.isEmpty ? "New To-Do" : t.title)
        (agent, kind, key) = (AgentKind.title(of: says.agent), says.kind, "\(t.id.uuidString) \(says.key)")
    }

    /// Everything in the library an agent waits for me on, and what one finished in the last day.
    public static func all(in s: LibrarySnapshot, now: Date = .now) -> [AgentNews] {
        s.todos.compactMap { t in
            if t.state == .completed, t.completedAt.map({ now.timeIntervalSince($0) > 86_400 }) ?? true { return nil }
            return AgentNews(t)
        }
    }

    /// Finishing is good to know, and needn't light up a screen.
    public var isQuiet: Bool { kind == .done }

    public var words: (title: String, subtitle: String?, body: String) {
        switch kind {
        case .asks(let question): ("\(agent) asks", title, question)
        case .needsMe: ("\(agent) needs you", nil, title)
        case .done: ("\(agent) finished", nil, title)
        }
    }
}

/// Which news I've been told of on this device, so a push, a sync in the background and the app itself never say one thing
/// twice. The app and its notification extension share it.
public struct AgentNewsLedger {
    private struct State: Codable {
        /// Whether the app has looked at the library yet. What it finds the first time isn't news.
        var began = false
        /// By key: when the extension said it, or 0 once the library here has it too.
        var told: [String: Double] = [:]
    }

    private let store: UserDefaults
    private static let key = "agentNewsTold"

    public init(store: UserDefaults) { self.store = store }

    private var state: State {
        get { store.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State() }
        nonmutating set { store.set(try? JSONEncoder().encode(newValue), forKey: Self.key) }
    }

    /// For the extension: notes that it's being said now. False if I've been told already.
    public func tell(_ news: AgentNews, now: Date = .now) -> Bool {
        var s = state
        guard s.told[news.key] == nil else { return false }
        s.told[news.key] = now.timeIntervalSince1970
        state = s
        return true
    }

    /// What in the library I haven't been told of. From here on I have.
    /// - Parameter synced: the library has all the server had at that time.
    public func new(in all: [AgentNews], synced: Date? = nil, now: Date = .now) -> [AgentNews] {
        let was = state, keys = Set(all.map(\.key))
        // One the extension told me of may not have been synced yet. Once it has, and is gone again, the same question can
        // be news another time.
        var s = State(began: true, told: was.told.filter { !keys.contains($0.key) && $0.value > max(now.addingTimeInterval(-86_400), synced ?? .distantPast).timeIntervalSince1970 })
        for key in keys { s.told[key] = 0 }
        if !was.began || s.told != was.told { state = s }
        return was.began ? all.filter { was.told[$0.key] == nil } : []
    }

    /// The keys of what the library had when it was last looked at. One that's gone from it since is over; one it never had
    /// may only be on its way.
    public var seen: Set<String> { Set(state.told.filter { $0.value == 0 }.keys) }

    public func forget() { store.removeObject(forKey: Self.key) }
}
