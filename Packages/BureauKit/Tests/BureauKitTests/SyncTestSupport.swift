import BureauClient
import BureauCore
import BureauEngine
import Foundation
import Synchronization
import Testing
@testable import BureauKit

/// Switches that make the in-process transport fail the way the real one does.
final class TransportControl: Sendable {
    struct State {
        var offline = false
        var status: Int?
        var resyncOnce = false
        var calls = 0
        var waitTimeout: Duration = .seconds(2)
    }

    let state = Mutex(State())

    var offline: Bool {
        get { state.withLock { $0.offline } }
        set { state.withLock { $0.offline = newValue } }
    }
    var status: Int? {
        get { state.withLock { $0.status } }
        set { state.withLock { $0.status = newValue } }
    }
    var calls: Int { state.withLock { $0.calls } }

    func requireResync() { state.withLock { $0.resyncOnce = true } }

    func check() throws {
        let s = state.withLock { s in s.calls += 1; return s }
        if s.offline { throw URLError(.notConnectedToInternet) }
        if let status = s.status { throw SealedClient.Failure.server(status: status, error: nil) }
    }

    func takeResync(since: Int64) -> Bool {
        state.withLock { s in
            guard s.resyncOnce, since > 0 else { return false }
            s.resyncOnce = false
            return true
        }
    }
}

/// A `ServerStore` in this process, called as one device, the way the server calls it for a sealed request.
struct LocalTransport: SyncTransport {
    let server: ServerStore
    let principal: Principal
    let control: TransportControl

    func push(_ request: PushRequest) async throws -> PushResponse {
        try control.check()
        return PushResponse(results: try server.push(request.ops, as: principal))
    }

    func pull(_ request: PullRequest) async throws -> PullResponse {
        try control.check()
        if control.takeResync(since: request.since) {
            return PullResponse(records: [], cursor: 0, more: false, resyncRequired: true)
        }
        return try server.pull(request, as: principal)
    }

    func wait(since: Int64) async throws -> WaitResponse {
        try control.check()
        let deadline = ContinuousClock.now + control.state.withLock { $0.waitTimeout }
        while ContinuousClock.now < deadline {
            let seq = try server.currentSeq()
            if seq > since { return WaitResponse(changed: true, seq: seq) }
            try await Task.sleep(for: .milliseconds(5))
            if control.offline { throw URLError(.networkConnectionLost) }
        }
        return WaitResponse(changed: false, seq: since)
    }
}

/// One device: its replica, its transport switches and its sync engine.
struct SyncDevice {
    let name: String
    let store: ReplicaStore
    let control = TransportControl()
    let engine: SyncEngine

    init(_ name: String, server: ServerStore, configure: (inout SyncEngine.Configuration) -> Void = { _ in }) throws {
        self.name = name
        store = try ReplicaStore(actor: .user(device: name), node: name)
        var configuration = SyncEngine.Configuration()
        configuration.watchesNetwork = false
        configuration.debounce = .milliseconds(10)
        configuration.sleep = { _ in try await Task.sleep(for: .milliseconds(5)) }
        configure(&configuration)
        engine = SyncEngine(store: store, transport: LocalTransport(server: server, principal: .device(name: name, scope: .all), control: control),
                            configuration: configuration)
    }
}

/// Whether every device shows exactly what the server has, with nothing left to send.
func syncConverged(_ devices: [SyncDevice], with server: ServerStore) throws -> Bool {
    let truth = try server.allRecords()
    for d in devices {
        guard try d.store.unconfirmedCount() == 0 else { return false }
        let view = try Dictionary(uniqueKeysWithValues: d.store.records().map { ($0.ref, $0) })
        guard view.count == truth.count else { return false }
        for s in truth where view[s.ref]?.fields != s.fields || view[s.ref]?.deleted != s.deleted { return false }
    }
    return true
}

/// Polls until `condition` holds, or fails the test after `timeout`.
func syncEventually(_ what: String, timeout: Duration = .seconds(10), isolation: isolated (any _Concurrency.Actor)? = #isolation,
                    _ condition: () async throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if try await condition() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    Issue.record("timed out waiting for \(what)", sourceLocation: sourceLocation)
}

/// Collects the delays the engine asked to sleep for, without sleeping long.
final class SleepRecorder: Sendable {
    let delays = Mutex<[Duration]>([])
    var count: Int { delays.withLock { $0.count } }
    var all: [Duration] { delays.withLock { $0 } }
    func record(_ d: Duration) { delays.withLock { $0.append(d) } }
}
