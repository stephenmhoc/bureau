import BureauCore
import Foundation
import Logging

extension ServerParts {
    /// Says so in the journal when Nightly has a key, isn't paused, and wrote nothing by the time it should have.
    @discardableResult
    public func checkNightly(logger: Logger, now: Date = Date()) async -> Bool {
        do {
            let auth = auth, store = store
            let missed = try await blocking {
                guard let made = try auth.workingAgents(now: now)[Nightly.agent] else { return nil as Int64? }
                return try store.noteMissedNightly(since: made, now: now) ? try store.currentSeq() : nil
            }
            guard let missed else { return false }
            await notifier.advance(to: missed)
            logger.notice("nightly wrote no entry")
            return true
        } catch {
            logger.error("checking on nightly failed", metadata: ["error": "\(type(of: error))"])
            return false
        }
    }

    /// Every ten minutes, which also catches up after the server was off at the time.
    public func watchNightly(logger: Logger) async {
        while (try? await Task.sleep(for: .seconds(600))) != nil { await checkNightly(logger: logger) }
    }
}
