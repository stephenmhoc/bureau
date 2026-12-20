import Foundation

/// The parts of the sealed protocol that live outside `BureauCore`'s sync types: inner routes, the headers every
/// sealed request carries, and the long-poll messages. Shared by the server and every client.
public enum Wire {
    /// Outer, unsealed endpoints. Nothing else is reachable without the envelope.
    public enum Outer {
        public static let keyConfig = "/key-config"
        public static let sealed = "/x"
        public static let health = "/healthz"
        public static let keyConfigType = "application/ohttp-keys"
        public static let requestType = "message/ohttp-req"
        public static let responseType = "message/ohttp-res"
    }

    /// Paths of the inner (sealed) requests.
    public enum Route {
        public static let push = "/v1/sync/push"
        public static let pull = "/v1/sync/pull"
        public static let wait = "/v1/sync/wait"
    }

    /// Headers inside the sealed request.
    public enum Header {
        public static let authorization = "authorization"
        /// Milliseconds since 1970. The server refuses requests more than `replayWindow` away from its clock.
        public static let time = "bureau-time"
        /// A fresh UUID per request. The server refuses one it has already seen inside the window.
        public static let requestID = "bureau-request-id"
        public static let protocolVersion = "bureau-protocol"
    }

    public static let replayWindow: TimeInterval = 300

    /// The authority put in inner requests. The server ignores it; only the path matters.
    public static let innerAuthority = "bureau"
}

/// Long poll: returns as soon as the server's sequence number passes `since`, or after the server's timeout.
public struct WaitRequest: Codable, Sendable, Equatable {
    public var since: Int64
    public init(since: Int64) { self.since = since }
}

public struct WaitResponse: Codable, Sendable, Equatable {
    /// True when the server has changes after `since`; pull to fetch them.
    public var changed: Bool
    /// The server's latest sequence number, as far as the caller should care.
    public var seq: Int64
    public init(changed: Bool, seq: Int64) { self.changed = changed; self.seq = seq }
}

/// The JSON body of any sealed error response.
public struct WireError: Codable, Sendable, Equatable {
    public var error: String
    public init(error: String) { self.error = error }
}
