import Foundation

/// Who made a change. This is the whole attribution model: every operation, record and revision carries one.
///
/// Wire form: `user/<device>`, `agent/<agent>/<session>` or `system/<job>`.
public enum Actor: Sendable, Hashable, Comparable, CustomStringConvertible {
    case user(device: String)
    case agent(agent: String, session: String)
    case system(job: String)

    public var description: String {
        switch self {
        case .user(let device): "user/\(device)"
        case .agent(let agent, let session): "agent/\(agent)/\(session)"
        case .system(let job): "system/\(job)"
        }
    }

    public init?(_ string: String) {
        let parts = string.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        switch (parts.first, parts.count) {
        case ("user", 2) where !parts[1].isEmpty: self = .user(device: parts[1])
        case ("agent", 3) where !parts[1].isEmpty && !parts[2].isEmpty: self = .agent(agent: parts[1], session: parts[2])
        case ("system", 2) where !parts[1].isEmpty: self = .system(job: parts[1])
        default: return nil
        }
    }

    public var isAgent: Bool { if case .agent = self { true } else { false } }
    public var isUser: Bool { if case .user = self { true } else { false } }

    public var agentName: String? { if case .agent(let name, _) = self { name } else { nil } }
    public var sessionID: String? { if case .agent(_, let session) = self { session } else { nil } }

    public static func < (lhs: Actor, rhs: Actor) -> Bool { lhs.description < rhs.description }
}

extension Actor: Codable {
    public init(from decoder: Decoder) throws {
        let string = try decoder.singleValueContainer().decode(String.self)
        guard let actor = Actor(string) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Not an actor: \(string)"))
        }
        self = actor
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}
