import BureauCore
import BureauEngine
import Foundation

public extension ReplicaStore {
    /// Sends the changes made here, and nothing more. For an app extension: it leaves pulling to the app's
    /// `SyncEngine`, so two processes never move the cursor at once. Both may send the same op, which is safe: the
    /// server answers a repeated op id as it did the first time.
    func sendOutbox(to transport: any SyncTransport) async throws {
        while true {
            let ops = try pending()
            if ops.isEmpty { return }
            let results = try await transport.push(PushRequest(ops: ops)).results
            try acknowledge(results)
            // A server that answers none of them would otherwise be asked forever.
            guard ops.contains(where: { results[$0.id] != nil }) else { return }
        }
    }
}
