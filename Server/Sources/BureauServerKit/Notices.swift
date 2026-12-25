import BureauCore
import BureauEngine
import BureauWire
import Foundation
import GRDB
import Logging
import Synchronization

/// Tells my phone and iPad at once when an agent needs me or has done what I gave it, and hints now and then that there's
/// something to sync. What to send is read from the op log after each commit and written down before it's sent.
public actor Notices {
    /// How long a notice is worth delivering.
    static let lifetime: TimeInterval = 86_400
    /// Silent pushes to one device are at least this far apart: iOS stops delivering them to an app that gets many.
    static let hintInterval: TimeInterval = 15 * 60
    /// A question put another way before I've answered it takes this long to be said again.
    static let repeatInterval: TimeInterval = 10 * 60

    private let store: ServerStore
    private let sender: APNsSender?
    private let logger: Logger
    nonisolated let presence = Presence()
    /// Environments the key or its settings don't work for, until when.
    private var held: [PushEnvironment: Date] = [:]
    /// Devices Apple asked to leave alone for a while, or couldn't be reached for.
    private var resting: [String: Date] = [:]

    public init(store: ServerStore, sender: APNsSender?, logger: Logger) throws {
        (self.store, self.sender, self.logger) = (store, sender, logger)
        try PushDevices.migrator.migrate(store.db)
    }

    public nonisolated var sends: Bool { sender != nil }

    // MARK: Routes

    /// Only for a device, and only about itself.
    nonisolated func route(_ request: BinaryHTTP.Request, caller: AuthStore.Caller) async throws -> BinaryHTTP.Response {
        guard let device = caller.deviceID, case .device(_, let scope) = caller.principal else { return InnerRouter.error(403, "only for a device") }
        let store = self.store
        if request.path == Wire.Route.noticeToken {
            let body = try JSONDecoder().decode(NoticeTokenRequest.self, from: request.body)
            guard body.isValid else { return InnerRouter.error(400, "bad token") }
            try await blocking { try store.db.write { try PushDevices.register(body, device: device, now: Date(), $0) } }
            return try InnerRouter.json(NoticeTokenResponse(sends: sends))
        }
        let body = try JSONDecoder().decode(NoticeTodoRequest.self, from: request.body)
        // The same whether it's gone or somewhere this device can't look.
        guard let todo = try await blocking({ try store.noticeTodo(body.todo, in: scope) }) else { return InnerRouter.error(404, "not found") }
        return try InnerRouter.json(todo)
    }

    // MARK: Running

    /// Follows the op log until cancelled. Returns at once without a key.
    public func run(_ notifier: SeqNotifier) async {
        guard let sender else { return }
        while !Task.isCancelled {
            var next: TimeInterval = 60, seq: Int64 = 0
            do {
                seq = try await read()
                next = try await deliver()
            } catch { logger.error("sending notices failed", metadata: ["error": "\(type(of: error))"]) }
            // Changes made by `admin` or another process say nothing, so it looks now and then anyway.
            if await notifier.wait(after: seq, timeout: .seconds(min(60, max(1, next)))) != nil, seq == 0 { try? await Task.sleep(for: .seconds(5)) }
        }
        await sender.shutdown()
    }

    /// Decides what the changes since last time call for, and writes that down with how far it got, in one transaction.
    @discardableResult
    func read(now: Date = Date()) async throws -> Int64 {
        let store = self.store
        while true {
            let (seq, more) = try await blocking { try store.db.write { db -> (Int64, Bool) in
                guard let cursor = try Int64.fetchOne(db, sql: "SELECT seq FROM push_cursor") else {
                    let last = try Int64.fetchOne(db, sql: "SELECT MAX(seq) FROM oplog") ?? 0
                    try db.execute(sql: "INSERT INTO push_cursor (id, seq) VALUES (1, ?)", arguments: [last])
                    return (last, false)
                }
                let changes = try store.noticeChanges(after: cursor, db)
                guard changes.cursor > cursor else { return (cursor, false) }
                try db.execute(sql: "UPDATE push_cursor SET seq = ?", arguments: [changes.cursor])
                for device in try PushDevices.all(db) { try Self.note(changes, for: device, store, now: now, db) }
                return (changes.cursor, changes.more)
            } }
            if !more { return seq }
        }
    }

    private static func note(_ changes: NoticeChanges, for device: PushDevices.Device, _ store: ServerStore, now: Date, _ db: Database) throws {
        let t = now.timeIntervalSince1970
        if device.alerts {
            for n in changes.notices where now.timeIntervalSince(n.at) < lifetime {
                guard try store.stillStands(n.kind, todo: n.todo, db), try store.visible(RecordRef(.todo, n.todo), in: device.scope, db) != nil else { continue }
                // One I've answered since isn't the same question put another way.
                let isAnswered = changes.changed.contains { $0.ref.id == n.todo && !$0.actor.isAgent }
                let shown = isAnswered ? nil : try Double.fetchOne(db, sql: "SELECT at FROM push_shown WHERE device = ? AND todo = ?", arguments: [device.id, n.todo.uuidString])
                try db.execute(sql: "INSERT OR REPLACE INTO push_queue (device, todo, kind, at, due) VALUES (?, ?, ?, ?, ?)",
                               arguments: [device.id, n.todo.uuidString, n.kind.rawValue, n.at.timeIntervalSince1970, n.kind == .ask ? max(t, (shown ?? 0) + repeatInterval) : t])
            }
        }
        // What I've answered or done, here or elsewhere. The phone takes its own notifications away, once it knows.
        let mine = Actor.user(device: device.name)
        var clears = false
        for todo in try String.fetchAll(db, sql: "SELECT todo FROM push_shown WHERE device = ?", arguments: [device.id]) {
            guard let id = UUID(uuidString: todo), try !store.stillStands(.ask, todo: id, db) || store.visible(RecordRef(.todo, id), in: device.scope, db) == nil else { continue }
            try db.execute(sql: "DELETE FROM push_shown WHERE device = ? AND todo = ?", arguments: [device.id, todo])
            // Done here, this phone already knows. And word that it's finished takes the question's place by itself.
            let isReplaced = try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM push_queue WHERE device = ? AND todo = ?)", arguments: [device.id, todo]) ?? false
            if !isReplaced, !changes.changed.contains(where: { $0.ref.id == id && $0.actor == mine }) { clears = true }
        }
        if try clears || changes.changed.contains(where: { try $0.actor != mine && store.visible($0.ref, in: device.scope, db) != nil }) {
            // When it was made, not when it was read: a device that was waiting has come for it by now.
            try db.execute(sql: "UPDATE push_device SET changed_at = ?, clears = max(clears, ?) WHERE device = ?", arguments: [(changes.last == .distantPast ? now : changes.last).timeIntervalSince1970, clears, device.id])
        }
    }

    /// Sends what's due. Returns how long until something else is.
    func deliver(now: Date = Date()) async throws -> TimeInterval {
        guard let sender else { return 60 }
        let store = self.store, t = now.timeIntervalSince1970
        var next: TimeInterval = 60
        let (devices, waiting) = try await blocking { try store.db.write { db in
            try db.execute(sql: "DELETE FROM push_queue WHERE at < ?", arguments: [t - Self.lifetime])
            return (try PushDevices.all(db), try Row.fetchAll(db, sql: "SELECT device, todo, kind, due, tries FROM push_queue ORDER BY at").map {
                (device: $0["device"] as String, todo: $0["todo"] as String, kind: $0["kind"] as String, due: $0["due"] as Double, tries: $0["tries"] as Int)
            })
        } }
        for device in devices {
            if let until = [held[device.environment], resting[device.id]].compactMap({ $0 }).max(), until > now { next = min(next, until.timeIntervalSince(now)); continue }
            var isReachable = true, wasTold = false
            for item in waiting where item.device == device.id && isReachable {
                guard item.due <= t else { next = min(next, item.due - t); continue }
                guard let todo = UUID(uuidString: item.todo), let kind = NoticeKind(rawValue: item.kind) else { continue }
                // Answered while it waited its turn.
                let (stands, asks) = try await blocking { try store.db.write { db in
                    let stands = try store.stillStands(kind, todo: todo, db) && store.visible(RecordRef(.todo, todo), in: device.scope, db) != nil
                    if !stands { try Self.settle(item.device, item.todo, db) }
                    return (stands, try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM push_shown WHERE device = ?)", arguments: [item.device]) ?? false)
                } }
                guard stands else { continue }
                let answer = await sender.send(.notice(kind, todo: todo, keeps: kind == .ask || !asks, now: now), to: device.token, device.environment, now: now)
                let wait = try await take(answer, for: device, item.tries, now: now)
                try await blocking { try store.db.write { db in
                    switch answer {
                    case .sent:
                        try Self.settle(item.device, item.todo, db)
                        if kind == .ask {
                            try db.execute(sql: "INSERT OR REPLACE INTO push_shown (device, todo, at) SELECT device, ?, ? FROM push_device WHERE device = ?", arguments: [item.todo, t, item.device])
                        }
                    case .dropped: try Self.settle(item.device, item.todo, db)
                    // Once the key is put right and the server started again, it goes at once.
                    case .refused: break
                    case .later, .gone:
                        try db.execute(sql: "UPDATE push_queue SET tries = tries + 1, due = ? WHERE device = ? AND todo = ?", arguments: [t + (wait ?? 0), item.device, item.todo])
                    }
                } }
                if answer == .sent { wasTold = true }
                if let wait { next = min(next, wait); isReachable = false }
            }
            // Not on the heels of a notice: the app, woken to sync, and its extension would both find it's news.
            if wasTold, device.changed != nil { next = min(next, 10); continue }
            if isReachable, let wait = try await hint(device, sender, now: now) { next = min(next, wait) }
        }
        return next
    }

    private static func settle(_ device: String, _ todo: String, _ db: Database) throws {
        try db.execute(sql: "DELETE FROM push_queue WHERE device = ? AND todo = ?", arguments: [device, todo])
    }

    /// A silent push, if the device has something to hear of and hasn't come for it. Returns how long until it's worth another look.
    private func hint(_ device: PushDevices.Device, _ sender: APNsSender, now: Date) async throws -> TimeInterval? {
        guard let changed = device.changed else { return nil }
        let store = self.store, id = device.id
        @Sendable func clear(_ sent: Bool) async throws {
            try await blocking { try store.db.write { db in
                // Changed again meanwhile, that's for the next time.
                try db.execute(sql: "UPDATE push_device SET changed_at = NULL, clears = 0 WHERE device = ? AND changed_at = ?", arguments: [id, changed])
                if sent { try db.execute(sql: "UPDATE push_device SET hinted_at = ? WHERE device = ?", arguments: [now.timeIntervalSince1970, id]) }
            } }
        }
        guard let uuid = UUID(uuidString: id), !presence.hasPulled(uuid, since: Date(timeIntervalSince1970: changed)) else { try await clear(false); return nil }
        // It hears of it that way, if it's still there: iOS may have stopped it without a word.
        if presence.isWaiting(uuid, now: now) { return Presence.grace }
        if !device.clears, let hinted = device.hinted, now.timeIntervalSince(hinted) < Self.hintInterval { return Self.hintInterval - now.timeIntervalSince(hinted) }
        let answer = await sender.send(.sync, to: device.token, device.environment, now: now)
        let wait = try await take(answer, for: device, 0, now: now)
        switch answer {
        case .sent: try await clear(true)
        case .dropped: try await clear(false)
        case .later, .refused, .gone: break
        }
        return wait
    }

    /// Does what an answer means for the device and its environment. Returns how long to leave them, if at all.
    private func take(_ answer: APNsAnswer, for device: PushDevices.Device, _ tries: Int, now: Date) async throws -> TimeInterval? {
        let store = self.store
        switch answer {
        case .sent: return nil
        case .gone(let since):
            // Registered again after Apple gave it up, it's a new one that happens to be the same.
            if let since, since < device.registered { return 60 * pow(2, Double(min(tries, 6))) }
            try await blocking { try store.db.write { try $0.execute(sql: "DELETE FROM push_device WHERE device = ? AND token = ?", arguments: [device.id, device.token]) } }
            logger.info("a device's push token has lapsed", metadata: ["device": "\(device.name)"])
            return 60
        case .later(let wait):
            let long = wait * pow(2, Double(min(tries, 6)))
            resting[device.id] = now.addingTimeInterval(long)
            return long
        case .dropped(let reason):
            logger.error("apple won't take a push", metadata: ["reason": "\(Self.word(reason))"])
            return nil
        case .refused(let reason):
            held[device.environment] = now.addingTimeInterval(30 * 60)
            logger.error("apple refuses this server's pushes; check the key, its id, the team and the topic", metadata: ["reason": "\(Self.word(reason))", "environment": "\(device.environment.rawValue)"])
            return 30 * 60
        }
    }

    /// Apple's reasons are single words. Anything else isn't for the log.
    private static func word(_ reason: String) -> String { reason.count <= 40 && reason.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } ? reason : "other" }
}

/// Which devices are here now, and when each last came for changes. Not kept: after a restart one silent push too many does no harm.
final class Presence: Sendable {
    /// How long one whose wait has just ended has to come for what ended it.
    static let grace: TimeInterval = 5
    private let state = Mutex<(waiting: [UUID: Int], left: [UUID: Date], pulled: [UUID: Date])>(([:], [:], [:]))

    func isWaiting(_ id: UUID, now: Date = Date()) -> Bool {
        state.withLock { s in s.waiting[id] != nil || s.left[id].map { now.timeIntervalSince($0) < Self.grace } ?? false }
    }
    func hasPulled(_ id: UUID, since: Date) -> Bool { state.withLock { $0.pulled[id].map { $0 >= since } ?? false } }
    /// When it asked, not when it was answered: a change made in between isn't in what it got.
    func pulls(_ id: UUID?, now: Date = Date()) { if let id { state.withLock { $0.pulled[id] = now } } }

    func whileWaiting<T>(_ id: UUID?, _ body: () async throws -> T) async rethrows -> T {
        guard let id else { return try await body() }
        state.withLock { $0.waiting[id, default: 0] += 1 }
        defer { state.withLock { $0.waiting[id] = $0.waiting[id].flatMap { $0 > 1 ? $0 - 1 : nil }; $0.left[id] = Date() } }
        return try await body()
    }
}
