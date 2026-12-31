import Foundation

/// The parts of the sealed protocol that live outside `BureauCore`'s sync types: inner routes, the headers every
/// sealed request carries, and the long-poll messages. Shared by the server and every client.
public enum Wire {
    /// Outer, unsealed endpoints. Nothing else is reachable without the envelope.
    public enum Outer {
        public static let keyConfig = "/key-config"
        public static let sealed = "/x"
        public static let health = "/healthz"
        /// The Mac app's public update feed and disk images (`GET /mac/<file>`), outside the envelope by design.
        public static let macReleases = "/mac"
        /// Encrypted images and files: `PUT` or `GET`, with a single-use ticket from a sealed request in the
        /// `bureau-ticket` header. The body is ciphertext whose key only ever travels sealed.
        public static let blob = "/b"
        public static let ticketHeader = "bureau-ticket"
        public static let blobType = "application/octet-stream"
        public static let keyConfigType = "application/ohttp-keys"
        public static let requestType = "message/ohttp-req"
        public static let responseType = "message/ohttp-res"
    }

    /// Paths of the inner (sealed) requests.
    public enum Route {
        public static let push = "/v1/sync/push"
        public static let pull = "/v1/sync/pull"
        public static let wait = "/v1/sync/wait"
        /// One record's history, a page at a time, for whoever may read the record.
        public static let history = "/v1/history"
        /// A note's revisions, a page at a time, and one revision's text, for whoever may read the note.
        public static let revisions = "/v1/notes/revisions"
        public static let revision = "/v1/notes/revision"
        /// What an agent's own key allows, so it offers only the tools that would work.
        public static let agentSelf = "/v1/agents/me"
        /// Tickets to send or fetch an attachment's encrypted bytes, for whoever may do that to the attachment.
        public static let uploadTicket = "/v1/blobs/upload"
        public static let downloadTicket = "/v1/blobs/download"

        // Adding a device. `register` and `claim` are the only routes that take no token: the setup code and the
        // registration's secret stand in for it.
        /// An owner device makes a single-use setup code for a new device.
        public static let invite = "/v1/devices/invite"
        /// A new device registers with a setup code and gets a verification code to show.
        public static let register = "/v1/devices/register"
        /// The new device asks whether it has been approved; once it has, the answer carries its token.
        public static let claim = "/v1/devices/claim"
        /// Devices, agents and pending registrations, for an owner device.
        public static let devices = "/v1/devices/list"
        public static let approve = "/v1/devices/approve"
        public static let deny = "/v1/devices/deny"
        public static let revokeDevice = "/v1/devices/revoke"
        /// Makes an agent (or adds a key to one) and returns its `bur_` key, once.
        public static let createAgentKey = "/v1/agents/create-key"
        public static let revokeAgent = "/v1/agents/revoke"
        public static let pauseAgent = "/v1/agents/pause"
        public static let agentLimits = "/v1/agents/limits"
        public static let agentAccess = "/v1/agents/access"
        /// Turns the address for agents on the web on or off.
        public static let agentWeb = "/v1/agents/web"
        /// Makes an agent, if it's new, and a single-use code for signing it in on the server's own page (OAuth).
        public static let agentSignInCode = "/v1/agents/sign-in-code"
        public static let revokeSignIn = "/v1/agents/revoke-sign-in"

        /// Routes that take no token.
        public static let unauthenticated: Set<String> = [register, claim]
    }

    /// Headers inside the sealed request.
    public enum Header {
        public static let authorization = "authorization"
        /// Milliseconds since 1970. The server refuses requests more than `replayWindow` away from its clock.
        public static let time = "bureau-time"
        /// A fresh UUID per request. The server refuses one it has already seen inside the window.
        public static let requestID = "bureau-request-id"
        public static let protocolVersion = "bureau-protocol"
        /// An agent's session id, so its ops can be grouped and undone together. Devices don't send it.
        public static let session = "bureau-session"
        /// On a 429, inside or outside the envelope: whole seconds to wait before trying again.
        public static let retryAfter = "retry-after"
    }

    public static let replayWindow: TimeInterval = 300
    public static let ticketLifetime: TimeInterval = 120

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

/// Asks for a ticket to send or fetch the bytes of one attachment, whose record the server already has.
public struct BlobTicketRequest: Codable, Sendable, Equatable {
    public var attachment: UUID
    public init(attachment: UUID) { self.attachment = attachment }

    /// The server has the attachment but its bytes haven't arrived: the device that added it is still sending them.
    public static let notUploaded = "not uploaded yet"
    /// The server has no room for more files.
    public static let storageFull = "storage full"
}

public struct BlobTicketResponse: Codable, Sendable, Equatable {
    /// Good for one request, started within `Wire.ticketLifetime`. nil when uploading what the server already has.
    public var ticket: String?
    /// The SHA-256 of the ciphertext, and its size.
    public var blob: String
    public var bytes: Int
    public init(ticket: String?, blob: String, bytes: Int) { self.ticket = ticket; self.blob = blob; self.bytes = bytes }
}
