import Crypto
import Foundation

/// The kinds of record Bureau stores. The raw value is the wire name. Lists come before what goes in them.
public enum RecordType: String, Codable, Sendable, CaseIterable, Hashable {
    case area, project, folder, heading, todo, note, attachment, link
    case agent, device, session, settings

    /// The protocol version that brought it. An app from before that can't read an answer with one in it, so the server
    /// tells it to update instead, once there's one to send: see `PullError.updateRequired`.
    public var since: Int {
        switch self {
        case .folder: 2
        default: 1
        }
    }
}

/// A reference to one record.
public struct RecordRef: Codable, Sendable, Hashable, CustomStringConvertible {
    public let type: RecordType
    public let id: UUID

    public init(_ type: RecordType, _ id: UUID) {
        self.type = type
        self.id = id
    }

    /// The record of an agent's session, whose id follows from the agent and the session.
    public static func session(_ session: String, of agent: String) -> RecordRef {
        var b = Array(SHA256.hash(data: Data("bureau session \(agent)/\(session)".utf8)).prefix(16))
        b[6] = (b[6] & 0x0F) | 0x80   // version 8: made our own way
        b[8] = (b[8] & 0x3F) | 0x80   // RFC 9562 variant
        return RecordRef(.session, UUID(uuid: (b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7], b[8], b[9], b[10], b[11], b[12], b[13], b[14], b[15])))
    }

    public var description: String { "\(type.rawValue)/\(id.uuidString.lowercased())" }
}

public extension UUID {
    /// A version 7 UUID: 48 bits of Unix milliseconds, then random bits, so ids sort by creation time.
    static func v7(now: Date = Date()) -> UUID {
        var rng = SystemRandomNumberGenerator()
        return v7(milliseconds: UInt64(max(0, now.timeIntervalSince1970 * 1000)), using: &rng)
    }

    static func v7<G: RandomNumberGenerator>(milliseconds ms: UInt64, using rng: inout G) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<6 { bytes[i] = UInt8(truncatingIfNeeded: ms >> UInt64(8 * (5 - i))) }
        for i in 6..<16 { bytes[i] = UInt8.random(in: 0...255, using: &rng) }
        bytes[6] = (bytes[6] & 0x0F) | 0x70   // version 7
        bytes[8] = (bytes[8] & 0x3F) | 0x80   // RFC 9562 variant
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
