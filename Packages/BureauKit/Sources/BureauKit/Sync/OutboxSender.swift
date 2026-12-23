import BureauCore
import BureauEngine
import Foundation

public extension ReplicaStore {
    /// Sends the changes made here, and nothing more. For an app extension: it leaves pulling to the app's
    /// `SyncEngine`, so two processes never move the cursor at once. Both may send the same op, which is safe: the
    /// server answers a repeated op id as it did the first time.
    func sendOutbox(to transport: any SyncTransport) async throws {
        while true {
            // What a restored server lost goes first, which takes a pull: the app's to do as well.
            if try isRejoining() { return }
            let request = try nextPush(), ops = request.ops
            if ops.isEmpty { return }
            let results = try await transport.push(request).results
            try acknowledge(results)
            // A server that answers none of them would otherwise be asked forever.
            guard ops.contains(where: { results[$0.id] != nil }) else { return }
        }
    }
}
