import BureauClient
import BureauCore
import BureauEngine
import BureauServerKit
import Foundation
import GRDB
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The auth store on its own: setup codes, registration, approval, claiming, revoking and agent keys.
@Suite struct AuthStoreTests {
    let auth: AuthStore
    let owner: UUID

    init() throws {
        auth = try AuthStore(db: DatabaseQueue())
        _ = try auth.newDeviceToken(name: "mac")
        owner = try #require(try auth.list(caller: UUID()).devices.first?.id)
    }

    func register(_ name: String = "work-mac", now: Date = Date()) throws -> RegisterResponse {
        let code = try auth.invite(by: owner, now: now).code
        return try auth.register(RegisterRequest(code: code, name: name, platform: .mac), now: now)
    }

    @Test func registerApproveClaim() throws {
        let reg = try register()
        #expect(!reg.approved && reg.verification.count == 6)
        #expect(try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret)).status == .pending)

        let pending = try auth.list(caller: owner).pending
        #expect(pending.map(\.verification) == [reg.verification] && pending.first?.name == "work-mac")

        let area = UUID()
        try auth.approve(ApproveRequest(registration: reg.registration, scope: Scope(areas: [area])))
        let claimed = try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret))
        #expect(claimed.status == .approved && claimed.name == "work-mac" && claimed.scope?.areas == [area])
        let token = try #require(claimed.token)
        #expect(token.hasPrefix("bud_"))

        let caller = try #require(try auth.caller(forToken: token))
        guard case .device(let name, let scope) = caller.principal else { Issue.record("not a device"); return }
        #expect(name == "work-mac" && scope.areas == [area] && !caller.isOwner)

        // Only hashes are stored.
        let dump = try auth.db.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM device").map(\.description).joined()
                + Row.fetchAll(db, sql: "SELECT * FROM registration").map(\.description).joined()
        }
        #expect(!dump.contains(token) && !dump.contains(reg.secret))

        // The device has used its token, so the registration can't mint another.
        #expect(try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret)).status == .expired)
        #expect(try auth.list(caller: owner).pending.isEmpty)
    }

    @Test func claimingAgainBeforeUseReplacesTheToken() throws {
        let reg = try register()
        try auth.approve(ApproveRequest(registration: reg.registration, scope: .all, name: "renamed"))
        let first = try #require(try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret)).token)
        let second = try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret))
        #expect(second.name == "renamed")
        #expect(try auth.caller(forToken: first) == nil)
        #expect(try auth.caller(forToken: try #require(second.token)) != nil)
    }

    @Test func wrongSecretIsNotFound() throws {
        let reg = try register()
        #expect(throws: AuthError.notFound) { try auth.claim(ClaimRequest(registration: reg.registration, secret: "guess")) }
        #expect(throws: AuthError.notFound) { try auth.claim(ClaimRequest(registration: UUID(), secret: reg.secret)) }
    }

    @Test func codesAreSingleUseAndExpire() throws {
        let invite = try auth.invite(by: owner)
        _ = try auth.register(RegisterRequest(code: invite.code, name: "a", platform: .cli))
        #expect(throws: AuthError.badCode) { try auth.register(RegisterRequest(code: invite.code, name: "b", platform: .cli)) }

        let old = try auth.invite(by: owner)
        #expect(throws: AuthError.badCode) {
            try auth.register(RegisterRequest(code: old.code, name: "c", platform: .cli), now: Date().addingTimeInterval(601))
        }
        #expect(throws: AuthError.badCode) { try auth.register(RegisterRequest(code: "0000-0000-0000", name: "d", platform: .cli)) }
        #expect(throws: AuthError.badCode) { try auth.register(RegisterRequest(code: "nope", name: "d", platform: .cli)) }

        // Typed by a person: lowercase, spaces, and O for 0.
        let typed = try auth.invite(by: owner)
        let sloppy = SetupCode.display(typed.code).lowercased().replacingOccurrences(of: "0", with: "o").replacingOccurrences(of: "-", with: " ")
        #expect(try auth.register(RegisterRequest(code: sloppy, name: "e", platform: .iphone)).verification.count == 6)
    }

    @Test func registrationsLapse() throws {
        let start = Date()
        let reg = try register(now: start)
        #expect(try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret), now: start.addingTimeInterval(601)).status == .expired)
        #expect(throws: AuthError.notFound) {
            try auth.approve(ApproveRequest(registration: reg.registration, scope: .all), now: start.addingTimeInterval(601))
        }
    }

    @Test func atMostThreePending() throws {
        for i in 0..<3 { _ = try register("d\(i)") }
        #expect(throws: AuthError.tooManyPending) { try register("d3") }
    }

    @Test func denied() throws {
        let reg = try register()
        try auth.deny(reg.registration)
        #expect(try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret)).status == .denied)
        #expect(throws: AuthError.notFound) { try auth.approve(ApproveRequest(registration: reg.registration, scope: .all)) }
    }

    @Test func namesAreUniqueAmongActiveDevices() throws {
        let reg = try register("mac")
        #expect(throws: AuthError.nameTaken) { try auth.approve(ApproveRequest(registration: reg.registration, scope: .all)) }
        try auth.approve(ApproveRequest(registration: reg.registration, scope: .all, name: "mac-2"))
        #expect(throws: AuthError.invalid("device names are lowercase letters, digits and dashes")) {
            try auth.register(RegisterRequest(code: try auth.invite(by: owner).code, name: "Bad Name", platform: .mac))
        }
    }

    @Test func ownerCodeRecoversWithoutApproval() throws {
        let oldToken = try auth.newDeviceToken(name: "phone")
        let code = try auth.issueOwnerCode()
        let reg = try auth.register(RegisterRequest(code: code.code, name: "phone", platform: .iphone))
        #expect(reg.approved)
        let claimed = try auth.claim(ClaimRequest(registration: reg.registration, secret: reg.secret))
        #expect(claimed.status == .approved && claimed.scope == .all)
        #expect(try auth.caller(forToken: oldToken) == nil)
        #expect(try auth.caller(forToken: try #require(claimed.token))?.isOwner == true)
    }

    @Test func revoking() throws {
        let token = try auth.newDeviceToken(name: "old-mac")
        let id = try #require(try auth.list(caller: owner).devices.first { $0.name == "old-mac" }?.id)
        #expect(throws: AuthError.forbidden("disconnect this device from its own settings instead")) { try auth.revoke(device: owner, by: owner) }
        try auth.revoke(device: id, by: owner)
        #expect(try auth.caller(forToken: token) == nil)
        #expect(try auth.list(caller: owner).devices.map(\.name) == ["mac"])
        #expect(throws: AuthError.notFound) { try auth.revoke(device: id, by: owner) }
        // The name is free again.
        #expect(try auth.caller(forToken: try auth.newDeviceToken(name: "old-mac")) != nil)
    }

    @Test func newTokenReplacesAnActiveDevicesToken() throws {
        let first = try auth.newDeviceToken(name: "cli")
        let second = try auth.newDeviceToken(name: "cli")
        #expect(try auth.caller(forToken: first) == nil && auth.caller(forToken: second) != nil)
        #expect(try auth.activeDevices().map(\.name) == ["cli", "mac"])
    }

    @Test func aNewTokenKeepsTheDevicesLimits() throws {
        let limits = Scope(areas: [UUID()])
        _ = try auth.newDeviceToken(name: "work-mac", scope: limits)
        _ = try auth.newDeviceToken(name: "work-mac")
        #expect(try auth.list(caller: owner).devices.first { $0.name == "work-mac" }?.scope == limits)
    }

    @Test func lastSeenIsRecorded() throws {
        let token = try auth.newDeviceToken(name: "seen")
        #expect(try auth.list(caller: owner).devices.first { $0.name == "seen" }?.lastSeen == nil)
        _ = try auth.caller(forToken: token)
        #expect(try auth.list(caller: owner).devices.first { $0.name == "seen" }?.lastSeen != nil)
    }

    @Test func legacyImportNeverUndoesTheDatabase() throws {
        let token = try auth.newDeviceToken(name: "phone")
        let id = try #require(try auth.list(caller: owner).devices.first { $0.name == "phone" }?.id)
        try auth.revoke(device: id, by: owner)
        let skipped = try auth.importLegacy([.init(name: "phone", tokenSHA256: AuthStore.hash(token)),
                                             .init(name: "cli", tokenSHA256: AuthStore.hash("cli-token"))])
        #expect(skipped == ["phone"])
        #expect(try auth.caller(forToken: token) == nil)
        #expect(try auth.caller(forToken: "cli-token") != nil)
        // Importing again changes nothing.
        #expect(try auth.importLegacy([.init(name: "cli", tokenSHA256: AuthStore.hash("cli-token"))]).isEmpty)
    }

    @Test func agentKeys() throws {
        let area = UUID()
        let key = try auth.createAgentKey(CreateAgentKeyRequest(name: "claude-code", permissions: may("read.todos", "create.todos"),
                                                                scope: Scope(areas: [area])))
        #expect(key.key.hasPrefix("bur_"))
        let caller = try #require(try auth.caller(forToken: key.key, session: "s1"))
        guard case .agent(let policy, let session) = caller.principal else { Issue.record("not an agent"); return }
        #expect(policy.name == "claude-code" && policy.permissions == may("read.todos", "create.todos") && policy.scope.areas == [area])
        #expect(session == "s1" && !caller.isOwner && caller.rateKey == "agent/claude-code")

        // A second key needs the agent's own policy: neither wider nor narrower access is granted by surprise.
        for (permissions, scope) in [(may(), Scope.all), (may("read.todos"), Scope(areas: [area])),
                                     (may("read.todos", "create.todos"), Scope())] as [([Permission], Scope)] {
            #expect(throws: AuthError.agentDiffers) {
                try auth.createAgentKey(CreateAgentKeyRequest(name: "claude-code", permissions: permissions, scope: scope))
            }
        }
        let second = try auth.createAgentKey(CreateAgentKeyRequest(name: "claude-code", permissions: may("create.todos", "read.todos"),
                                                                   scope: Scope(areas: [area])))
        guard case .agent(let p2, _) = try auth.caller(forToken: second.key)?.principal else { Issue.record("no agent"); return }
        #expect(p2.permissions == may("read.todos", "create.todos"))
        #expect(try auth.list(caller: owner).agents.first?.keys == 2)

        try auth.setPaused(agent: "claude-code", true)
        guard case .agent(let p3, _) = try auth.caller(forToken: key.key)?.principal else { Issue.record("no agent"); return }
        #expect(p3.paused)

        try auth.revoke(agent: "claude-code")
        #expect(try auth.caller(forToken: key.key) == nil && auth.caller(forToken: second.key) == nil)
        #expect(try auth.list(caller: owner).agents.isEmpty)
    }

    @Test func anAgentsKindAndNewKeys() throws {
        func make(_ name: String = "muse", remote: Bool? = true, replaces: Bool? = nil, _ permissions: [Permission] = may("read.todos")) throws -> String {
            try auth.createAgentKey(CreateAgentKeyRequest(name: name, permissions: permissions, scope: .all, kind: "muse", remote: remote, replaces: replaces)).key
        }
        let first = try make()
        #expect(try auth.caller(forToken: first)?.isRemote == true)
        #expect(try auth.caller(forToken: make("local", remote: nil))?.isRemote == false)
        let listed = try auth.list(caller: owner).agents
        #expect(listed.map(\.name) == ["local", "muse"] && listed.map(\.remote) == [false, true] && listed.last?.kind == "muse")

        // Whether it may connect from the web can't change under a key it has.
        #expect(throws: AuthError.agentDiffers) { try make(remote: false) }
        // A refused request leaves the old key working.
        #expect(throws: AuthError.agentDiffers) { try make(replaces: true, may()) }
        #expect(try auth.caller(forToken: first) != nil)

        let second = try make(remote: nil)
        #expect(try auth.caller(forToken: first) != nil && auth.caller(forToken: second)?.isRemote == true)
        let third = try make(replaces: true)
        #expect(try auth.caller(forToken: first) == nil && auth.caller(forToken: second) == nil && auth.caller(forToken: third) != nil)
        #expect(try auth.list(caller: owner).agents.last?.keys == 1)

        try auth.revoke(agent: "muse")
        #expect(try auth.caller(forToken: make(remote: nil))?.isRemote == false)
    }

    @Test func agentKeysExpire() throws {
        let key = try auth.createAgentKey(CreateAgentKeyRequest(name: "nightly", permissions: may("read.notes"), scope: .all,
                                                                expiresAt: Date().addingTimeInterval(60)))
        #expect(try auth.caller(forToken: key.key) != nil)
        #expect(try auth.caller(forToken: key.key, now: Date().addingTimeInterval(61)) == nil)
    }
}

@Suite struct RateLimitUnits {
    @Test func bucketsRefill() {
        let limiter = RateLimiter(.init(capacity: 2, perSecond: 0.5))
        #expect(limiter.take("a", now: 0) == .allowed)
        #expect(limiter.take("a", now: 0) == .allowed)
        #expect(limiter.take("a", now: 0) == .limited(retryAfter: 2))
        #expect(limiter.take("b", now: 0) == .allowed)
        #expect(limiter.check("a", now: 1) == .limited(retryAfter: 1))
        #expect(limiter.take("a", now: 2) == .allowed)
        #expect(limiter.take("a", now: 100) == .allowed && limiter.take("a", now: 100) == .allowed)
        #expect(limiter.take("a", now: 100) != .allowed)
    }

    @Test func tableStaysBounded() {
        let limiter = RateLimiter(.init(capacity: 5, perSecond: 1), maxKeys: 100)
        for i in 0..<1000 { _ = limiter.take("k\(i)", now: Double(i) / 100) }
        #expect(limiter.count <= 100)
    }

    @Test func rulesFromEnvironment() throws {
        let limits = try RateLimits.fromEnvironment(["BUREAU_RATE_IP": "10/60"])
        #expect(limits.perIP == .init(capacity: 10, perSecond: 1))
        #expect(throws: ConfigError.self) { try RateLimits.fromEnvironment(["BUREAU_RATE_CALLER": "fast"]) }
    }

    @Test func connectingIPOnlyFromTrustedProxies() async throws {
        let proxies = try TrustedProxies(["172.16.0.0/12", "fd00::/8", "localhost"])
        #expect(await proxies.clientAddress(peer: "172.20.0.5", forwarded: "203.0.113.9") == "203.0.113.9")
        #expect(await proxies.clientAddress(peer: "::ffff:172.20.0.5", forwarded: "2001:db8::1") == "2001:db8:0:0::/64")
        #expect(await proxies.clientAddress(peer: "fd12::1", forwarded: "203.0.113.9") == "203.0.113.9")
        #expect(await proxies.clientAddress(peer: "127.0.0.1", forwarded: "203.0.113.9") == "203.0.113.9")
        // Anyone else's header is ignored, and so is a header that isn't an address.
        #expect(await proxies.clientAddress(peer: "198.51.100.7", forwarded: "203.0.113.9") == "198.51.100.7")
        #expect(await proxies.clientAddress(peer: "172.20.0.5", forwarded: "not-an-ip") == "172.20.0.5")
        #expect(await proxies.clientAddress(peer: "172.20.0.5", forwarded: nil) == "172.20.0.5")
        #expect(await TrustedProxies.none.clientAddress(peer: "172.20.0.5", forwarded: "203.0.113.9") == "172.20.0.5")
        #expect(throws: ConfigError.self) { try TrustedProxies(["10.0.0.0/33"]) }
        #expect(throws: ConfigError.self) { try TrustedProxies(["bad host!"]) }
    }
}

/// Registration, management and limits through the real sealed endpoint.
@Suite struct SealedRegistration {
    @Test func addADeviceEndToEnd() async throws {
        let h = try Harness()
        try await h.run { url in
            let mac = h.client(url, device: "mac")
            let anonymous = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config)

            // The Mac files one to-do in an area and leaves one unfiled.
            let area = RecordRef(.area, .v7())
            let macReplica = try Harness.replica("mac")
            try macReplica.perform(.create(["title": "Work"]), on: area)
            try macReplica.perform(.create(["title": "In Work", "state": "open", "area": .string(area.id.uuidString.lowercased())]),
                                   on: RecordRef(.todo, .v7()))
            try macReplica.perform(.create(["title": "Unfiled", "state": "open"]), on: RecordRef(.todo, .v7()))
            try await sync(macReplica, mac)

            let invite = try await mac.invite()
            let reg = try await anonymous.register(RegisterRequest(code: SetupCode.display(invite.code), name: "work-laptop", platform: .mac))
            #expect(try await anonymous.claim(ClaimRequest(registration: reg.registration, secret: reg.secret)).status == .pending)

            let list = try await mac.devices()
            #expect(list.pending.first?.verification == reg.verification)
            #expect(list.devices.map(\.name).sorted() == ["mac", "phone"])
            #expect(list.devices.first { $0.id == list.you }?.name == "mac")

            try await mac.approve(ApproveRequest(registration: reg.registration, scope: Scope(areas: [area.id])))
            let claimed = try await anonymous.claim(ClaimRequest(registration: reg.registration, secret: reg.secret))
            let token = try #require(claimed.token)

            // The new device syncs its scope and nothing else.
            let laptop = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config, token: token)
            let laptopReplica = try Harness.replica("work-laptop")
            try await sync(laptopReplica, laptop)
            #expect(try laptopReplica.records(.todo).map { $0.fields["title"] } == ["In Work"])

            // A scoped device can't manage devices.
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "only a device with the whole library can manage devices")) {
                try await laptop.invite()
            }

            let laptopID = try #require(try await mac.devices().devices.first { $0.name == "work-laptop" }?.id)
            #expect(try await mac.devices().devices.first { $0.name == "work-laptop" }?.lastSeen != nil)
            try await mac.revoke(device: laptopID)
            await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) {
                try await laptop.pull(PullRequest(since: 0))
            }
        }
    }

    @Test func badSetupCodeIsForbidden() async throws {
        let h = try Harness()
        try await h.run { url in
            let anonymous = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config)
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "that setup code isn't valid; make a new one")) {
                try await anonymous.register(RegisterRequest(code: "ABCD-EFGH-JKMN", name: "x", platform: .cli))
            }
            // No token, no syncing.
            await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) {
                try await anonymous.pull(PullRequest(since: 0))
            }
        }
    }

    @Test func agentKeyActsAsItsAgent() async throws {
        let h = try Harness()
        try await h.run { url in
            let mac = h.client(url, device: "mac")
            let key = try await mac.createAgentKey(CreateAgentKeyRequest(name: "claude-code", permissions: may("read.todos", "create.todos"),
                                                                         scope: Scope(unfiled: true)))
            var agent = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config, token: key.key)
            agent.agentSession = "s-1"
            let replica = try ReplicaStore(actor: .agent(agent: "claude-code", session: "s-1"), node: "agent")
            let todo = RecordRef(.todo, .v7())
            try replica.perform(.create(["title": "Suggested", "state": "suggested"]), on: todo)
            try await sync(replica, agent)
            let stored = try #require(try h.parts.store.record(todo))
            #expect(stored.createdBy == .agent(agent: "claude-code", session: "s-1"))

            // Agents can't manage anything.
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "only a device with the whole library can manage devices")) {
                try await agent.devices()
            }
            #expect(try await mac.devices().agents.first?.lastUsed != nil)

            try await mac.setPaused(agent: "claude-code", true)
            await #expect(throws: SealedClient.Failure.server(status: 423, error: "paused")) { try await agent.pull(PullRequest(since: 0)) }
            await #expect(throws: SealedClient.Failure.server(status: 423, error: "paused")) { try await agent.wait(since: 0) }
            try await mac.revoke(agent: "claude-code")
            await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) { try await agent.pull(PullRequest(since: 0)) }
        }
    }

    @Test func anAgentsAccessChangesUnderItsKey() async throws {
        let h = try Harness(), work = UUID()
        try await h.run { url in
            let mac = h.client(url, device: "mac")
            let key = try await mac.createAgentKey(CreateAgentKeyRequest(name: "scout", permissions: may("read.todos"), scope: .all)).key
            let agent = SealedClient(baseURL: url, keyConfig: h.parts.config.keys.config, token: key)
            try await mac.setAccess(agent: "scout", permissions: may("read.notes", "create.todos"), scope: Scope(areas: [work]))
            let me = try await agent.agentSelf()
            #expect(me.permissions == may("read.notes", "create.todos") && me.scope == Scope(areas: [work]))
            let listed = try await mac.devices().agents.first
            #expect(listed?.permissions.count == 4 && listed?.scope == Scope(areas: [work]))
            await #expect(throws: SealedClient.Failure.server(status: 400, error: "delete.notes.yours needs read.notes.yours too")) {
                try await mac.setAccess(agent: "scout", permissions: [.delete(.notes, .yours)], scope: .all)
            }
            // An app from before 0.11 is told what to do about it.
            let old = try await mac.send(BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: Wire.Route.agentAccess, headers: [("content-type", "application/json")],
                                                            body: Data(#"{"name":"scout","permissions":["read_todos"],"scope":{"everything":true,"areas":[],"projects":[],"journal":false,"unfiled":false}}"#.utf8)))
            #expect(old.status == 400 && String(decoding: old.body, as: UTF8.self).contains("Update Bureau"))
            // It can't give itself more, and only an agent there is can be changed.
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "only a device with the whole library can manage devices")) {
                try await agent.setAccess(agent: "scout", permissions: Permission.allCases, scope: .all)
            }
            await #expect(throws: SealedClient.Failure.server(status: 404, error: "not found")) { try await mac.setAccess(agent: "nobody", permissions: [], scope: .all) }
        }
    }

    @Test func perAddressLimitBeforeAuth() async throws {
        var limits = RateLimits()
        limits.perIP = .init(capacity: 3, perSecond: 0.01)
        let h = try Harness(rateLimits: limits)
        try await h.run { url in
            let mac = h.client(url, device: "mac")
            for _ in 0..<3 { _ = try await mac.pull(PullRequest(since: 0)) }
            do { _ = try await mac.pull(PullRequest(since: 0)); Issue.record("not held up") } catch SealedClient.Failure.rateLimited(let after) {
                // 100 seconds from the first, some of which have gone by on a slow machine.
                #expect((80...100).contains(try #require(after)))
            }
        }
    }

    @Test func perCallerLimitIsSealed() async throws {
        var limits = RateLimits()
        limits.perCaller = .init(capacity: 2, perSecond: 0.01)
        let h = try Harness(rateLimits: limits)
        try await h.run { url in
            let mac = h.client(url, device: "mac"), phone = h.client(url, device: "phone")
            for _ in 0..<2 { _ = try await mac.pull(PullRequest(since: 0)) }
            do { _ = try await mac.pull(PullRequest(since: 0)); Issue.record("not held up") } catch SealedClient.Failure.rateLimited(let after) {
                #expect((80...100).contains(try #require(after)))
            }
            // Another device has its own allowance.
            _ = try await phone.pull(PullRequest(since: 0))
        }
    }

    @Test func repeatedFailuresShutOutTheAddress() async throws {
        var limits = RateLimits()
        limits.failuresPerIP = .init(capacity: 3, perSecond: 0.01)
        let h = try Harness(rateLimits: limits)
        try await h.run { url in
            let wrong = h.client(url, device: "mac", token: "wrong")
            for _ in 0..<3 {
                await #expect(throws: SealedClient.Failure.server(status: 401, error: "unauthorized")) { try await wrong.pull(PullRequest(since: 0)) }
            }
            // Now even the right token from this address waits.
            do { _ = try await h.client(url, device: "mac").pull(PullRequest(since: 0)); Issue.record("not held up") } catch SealedClient.Failure.rateLimited(let after) {
                #expect((80...100).contains(try #require(after)))
            }
        }
    }

    @Test func connectingIPSeparatesClientsBehindTheTunnel() async throws {
        var limits = RateLimits()
        limits.perIP = .init(capacity: 1, perSecond: 0.01)
        let h = try Harness(rateLimits: limits, trustedProxies: try TrustedProxies(["127.0.0.1", "::1"]))
        try await h.run { url in
            func post(from ip: String) async throws -> Int {
                let inner = BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: Wire.Route.pull)
                let sealed = try Envelope.seal(BinaryHTTP.encode(inner), to: h.parts.config.keys.config)
                var request = URLRequest(url: url.appending(path: "x"))
                request.httpMethod = "POST"
                request.setValue(Wire.Outer.requestType, forHTTPHeaderField: "Content-Type")
                request.setValue(ip, forHTTPHeaderField: "CF-Connecting-IP")
                request.httpBody = sealed.body
                let (_, response) = try await URLSession.shared.data(for: request)
                return (response as! HTTPURLResponse).statusCode
            }
            let first = try await post(from: "203.0.113.1")
            let again = try await post(from: "203.0.113.1")
            let other = try await post(from: "203.0.113.2")
            #expect(first == 200 && again == 429 && other == 200)
        }
    }

    /// Agents a server from before made have what they had, said the new way.
    @Test func anUpdateKeepsWhatEachAgentMay() throws {
        let db = try DatabaseQueue(), old = try AuthStore(db: db)
        func add(_ name: String, _ permissions: [String], notes: Int?) throws {
            _ = try old.createAgentKey(CreateAgentKeyRequest(name: name, permissions: [], scope: .all, limits: notes.map { AgentLimits(suggestions: 100, needsYou: 10, notes: $0) }))
            try db.write { try $0.execute(sql: "UPDATE agent SET permissions = ? WHERE name = ?", arguments: [String(decoding: JSONEncoder().encode(permissions), as: UTF8.self), name]) }
        }
        try add("reads", ["read_todos", "read_journal"], notes: 40)
        try add("writes", ["write_journal"], notes: 25)
        try add("neither", ["read_todos"], notes: nil)
        try db.write { try $0.execute(sql: "DELETE FROM grdb_migrations WHERE identifier LIKE 'auth-v6%' OR identifier LIKE 'auth-v8%'") }
        let agents = try AuthStore(db: db).list(caller: UUID()).agents
        #expect(agents.map(\.name) == ["neither", "reads", "writes"])
        let journal: Set<Permission> = may("read.journal", "create.journal", "update.journal.own", "delete.journal.own")
        let todos: Set<Permission> = may("read.todos")
        #expect(agents.map { Set($0.permissions) } == [todos, journal.union(todos), journal])
        #expect(agents.map(\.limits?.notes) == [20, 200, 25], "one I set stays")
        #expect(agents[1].limits?.suggestions == 100)
        #expect(try AuthStore(db: db).list(caller: UUID()).agents == agents, "once")
    }
}
