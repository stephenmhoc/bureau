import BureauClient
import BureauCore
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Adding this device to a server with a setup code: register, show the verification code, wait for an owner device
/// to approve, then keep the token it hands out.
///
///     let pending = try await DeviceRegistration.register(invitation, name: "work-mac", platform: .mac)
///     show(pending.verification)
///     let connection = try await DeviceRegistration.waitForApproval(pending)
public enum DeviceRegistration {
    public enum Failure: Error, Equatable, LocalizedError {
        case denied
        case expired
        /// The server says the setup code is wrong, used or lapsed.
        case badCode
        case tooManyPending

        public var errorDescription: String? {
            switch self {
            case .denied: "The other device declined this one."
            case .expired: "The registration lapsed before it was approved. Make a new setup code and try again."
            case .badCode: "That setup code isn't valid any more. Make a new one on a device that's already set up."
            case .tooManyPending: "Too many devices are waiting for approval. Approve or decline them first."
            }
        }
    }

    /// A registration waiting for approval. Holds the secret that claims the token: keep it only in memory.
    public struct Pending: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
        /// Without the secret, in case it's ever printed or logged.
        public var description: String { "Pending(\(name))" }
        public var debugDescription: String { description }
        public var customMirror: Mirror { Mirror(self, children: ["name": name]) }

        public var invitation: Invitation
        public var registration: UUID
        public var secret: String
        /// Six digits to compare with what the approving device shows.
        public var verification: String
        public var name: String
        public var expiresAt: Date
        /// Approved already: a recovery code.
        public var approved: Bool
    }

    public static func register(_ invitation: Invitation, name: String, platform: DevicePlatform,
                                session: URLSession = .shared) async throws -> Pending {
        let client = try invitation.client(session: session)
        do {
            let r = try await client.register(RegisterRequest(code: invitation.code, name: name, platform: platform))
            return Pending(invitation: invitation, registration: r.registration, secret: r.secret, verification: r.verification,
                           name: name, expiresAt: r.expiresAt, approved: r.approved)
        } catch SealedClient.Failure.server(let status, _) where status == 403 {
            throw Failure.badCode
        } catch SealedClient.Failure.rateLimited(retryAfter: nil) {
            // Its rate limits say when to try again; this refusal can't.
            throw Failure.tooManyPending
        }
    }

    /// Asks every `interval` until the registration is approved, declined or lapses. Honours the server's
    /// `Retry-After`, rides out a dropped network for a while, and stops when the task is cancelled.
    public static func waitForApproval(_ pending: Pending, interval: Duration = .seconds(2), session: URLSession = .shared,
                                       sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                                       nodeID: String = Connection.newNodeID()) async throws -> Connection {
        let client = try pending.invitation.client(session: session)
        var transientFailures = 0
        while true {
            try Task.checkCancellation()
            var delay = interval
            do {
                let answer = try await client.claim(ClaimRequest(registration: pending.registration, secret: pending.secret))
                transientFailures = 0
                switch answer.status {
                case .approved:
                    guard let token = answer.token, let name = answer.name else { throw SealedClient.Failure.badResponse }
                    return Connection(serverURL: pending.invitation.serverURL, keyConfig: pending.invitation.keyConfig, token: token,
                                      deviceName: name, nodeID: nodeID)
                case .denied: throw Failure.denied
                case .expired: throw Failure.expired
                case .pending: break
                }
            } catch SealedClient.Failure.rateLimited(let after) {
                delay = max(interval, .seconds(after ?? 10))
            } catch SealedClient.Failure.server(let status, _) where status == 404 {
                throw Failure.expired
            } catch let error as URLError where error.code != .cancelled {
                transientFailures += 1
                if transientFailures > 30 { throw error }
                delay = .seconds(min(30, 2 * transientFailures))
            } catch SealedClient.Failure.transport(let status) where status >= 500 {
                // The tunnel, or the server restarting. Giving up would throw away an approval that may be on its way.
                transientFailures += 1
                if transientFailures > 30 { throw SealedClient.Failure.transport(status: status) }
                delay = .seconds(min(30, 2 * transientFailures))
            }
            try await sleep(delay)
        }
    }
}
