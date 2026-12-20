import BureauClient
import BureauCore
import Foundation

/// The three sync calls, so the engine runs the same against the sealed client and an in-process server in tests.
public protocol SyncTransport: Sendable {
    func push(_ request: PushRequest) async throws -> PushResponse
    func pull(_ request: PullRequest) async throws -> PullResponse
    /// A long poll: returns when the server passes `since`, or after the server's timeout (about 50 seconds).
    /// Must give up promptly when its task is cancelled.
    func wait(since: Int64) async throws -> WaitResponse
}

extension SealedClient: SyncTransport {}
