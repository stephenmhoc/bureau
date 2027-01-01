import BureauWire
import BureauCore
import BureauEngine
import Foundation
import Logging

/// Handles requests once they're out of the envelope. Everything here is sealed on the way back, errors included.
public struct InnerRouter: Sendable {
    let store: ServerStore
    let auth: AuthStore
    let notifier: SeqNotifier
    let blobs: BlobService?
    let limiters: Limiters
    let replay: ReplayGuard
    /// For the routes without a token, apart, so filling it can't shut out devices that have one.
    let openReplay: ReplayGuard
    let waitTimeout: Duration
    let logger: Logger
    /// Where agents on the web reach this server while that's turned on, for Settings to show. nil: there's nothing to turn on.
    let agentAddress: String?
    let notices: Notices?
    let presence: Presence

    public init(store: ServerStore, auth: AuthStore, notifier: SeqNotifier, blobs: BlobService? = nil, limiters: Limiters, replay: ReplayGuard,
                waitTimeout: Duration, logger: Logger, agentAddress: String? = nil, notices: Notices? = nil) {
        self.agentAddress = agentAddress
        self.notices = notices
        presence = notices?.presence ?? Presence()
        self.store = store
        self.auth = auth
        self.notifier = notifier
        self.blobs = blobs
        self.limiters = limiters
        self.replay = replay
        openReplay = ReplayGuard(window: replay.window, limit: 10_000)
        self.waitTimeout = waitTimeout
        self.logger = logger
    }

    /// `clientIP` is the address rate limits count against; see `TrustedProxies`.
    /// - Parameter policy: for an agent on the web, what the caller has already been found to be allowed. If that isn't so any more, nothing is
    ///   done and the answer is `accessChanged`.
    public func handle(_ request: BinaryHTTP.Request, clientIP: String = "local", expecting policy: AgentPolicy? = nil) async -> BinaryHTTP.Response {
        let started = ContinuousClock.now
        let response = await route(request, ip: clientIP, expecting: policy)
        // Route and status only: never bodies, tokens or record contents.
        logger.debug("sealed request", metadata: [
            "route": "\(request.path)", "status": "\(response.status)", "elapsed": "\(ContinuousClock.now - started)",
        ])
        return response
    }

    static let accessChanged = 412

    /// Counts a wrong token, setup code or claim secret against the address.
    private func failed(_ ip: String) {
        _ = limiters.failures.take("ip/\(ip)")
    }

    func route(_ request: BinaryHTTP.Request, ip: String, expecting policy: AgentPolicy? = nil) async -> BinaryHTTP.Response {
        guard request.method == "POST" else { return Self.error(405, "method not allowed") }
        let auth = self.auth
        let open = Wire.Route.unauthenticated.contains(request.path)
        var caller: AuthStore.Caller?
        if open {
            // Setup codes are the only thing guarding these, so they're limited by address, tightly for registering.
            if request.path == Wire.Route.register, case .limited(let after) = limiters.registrations.take("ip/\(ip)") {
                return Self.tooMany(after)
            }
        } else {
            // Auth first, so nobody without a token can fill the replay cache.
            let session = request.header(Wire.Header.session)
            if let session, session.range(of: "\\A[A-Za-z0-9_-]{1,64}\\z", options: .regularExpression) == nil {
                return Self.error(400, "bad session id")
            }
            guard let header = request.header(Wire.Header.authorization), header.hasPrefix("Bearer ") else {
                failed(ip)
                return Self.error(401, "unauthorized")
            }
            let answer: AuthStore.Caller?
            do {
                answer = try await blocking { try auth.caller(forToken: String(header.dropFirst("Bearer ".count)), session: session, web: policy != nil) }
            } catch {
                // The database failed, which says nothing about the token. A 401 would sign the device out.
                return unavailable(request, error)
            }
            guard let found = answer else {
                failed(ip)
                return Self.error(401, "unauthorized")
            }
            if let policy {
                guard case .agent(policy, _) = found.principal else { return Self.error(Self.accessChanged, "access changed") }
            }
            if case .limited(let after) = limiters.perCaller.take(found.rateKey) { return Self.tooMany(after) }
            caller = found
        }

        guard let timeText = request.header(Wire.Header.time), let ms = Int64(timeText),
              let requestID = request.header(Wire.Header.requestID), UUID(uuidString: requestID) != nil
        else { return Self.error(400, "missing replay headers") }
        switch await (open ? openReplay : replay).check(id: requestID, time: Date(timeIntervalSince1970: Double(ms) / 1000)) {
        case .ok: break
        case .stale: return Self.error(400, "clock skew")
        case .replayed: return Self.error(409, "replayed")
        case .full: return Self.tooMany(60)
        }
        if let v = request.header(Wire.Header.protocolVersion), let n = Int(v), n < ProtocolVersion.minimumSupported {
            return Self.error(426, "update Bureau")
        }

        do {
            // Sync requests change nothing the second time, and their replies are sealed to whoever sent them first: a
            // blob's ticket too, so writing each of these down would only keep everyone waiting for the disk.
            if ![Wire.Route.push, Wire.Route.pull, Wire.Route.wait, Wire.Route.history, Wire.Route.revisions, Wire.Route.revision,
                 Wire.Route.agentSelf, Wire.Route.uploadTicket, Wire.Route.downloadTicket].contains(request.path) {
                let keep = 2 * replay.window
                guard try await blocking({ try auth.isFirstUse(ofRequest: requestID, keep: keep) }) else { return Self.error(409, "replayed") }
            }
            if open {
                return try await routeOpen(request, ip: ip)
            }
            guard let caller else { return Self.error(401, "unauthorized") }
            let principal = caller.principal
            switch request.path {
            case Wire.Route.push:
                let body = try JSONDecoder().decode(PushRequest.self, from: request.body)
                let store = self.store
                let (response, seq) = try await blocking {
                    let response = try store.push(body, as: principal)
                    return (response, try store.currentSeq())
                }
                await notifier.advance(to: seq)
                let over = response.results.values.count { if case .rejected(OpError.limitReached("").code, _) = $0 { true } else { false } }
                if over > 0, case .agent(let policy, _) = principal {
                    logger.notice("agent refused: over its daily limit", metadata: ["agent": "\(policy.name)", "count": "\(over)"])
                }
                return try Self.json(response)
            case Wire.Route.pull:
                let body = try JSONDecoder().decode(PullRequest.self, from: request.body)
                let store = self.store
                presence.pulls(caller.deviceID)
                let version = request.header(Wire.Header.protocolVersion).flatMap { Int($0) } ?? ProtocolVersion.minimumSupported
                return try Self.json(try await blocking { try store.pull(body, as: principal, version: version) })
            case Wire.Route.wait:
                if case .agent(let policy, _) = principal, policy.paused { throw PullError.agentPaused }
                let body = try JSONDecoder().decode(WaitRequest.self, from: request.body)
                if let seq = await presence.whileWaiting(caller.deviceID, { await notifier.wait(after: body.since, timeout: waitTimeout) }) {
                    return try Self.json(WaitResponse(changed: true, seq: seq))
                }
                return try Self.json(WaitResponse(changed: false, seq: await notifier.seq))
            case Wire.Route.history:
                let body = try JSONDecoder().decode(HistoryRequest.self, from: request.body)
                let store = self.store
                return try Self.json(try await blocking { try store.history(body, as: principal) })
            case Wire.Route.revisions:
                let body = try JSONDecoder().decode(RevisionsRequest.self, from: request.body)
                let store = self.store
                return try Self.json(try await blocking { try store.revisions(body, as: principal) })
            case Wire.Route.revision:
                let body = try JSONDecoder().decode(RevisionRequest.self, from: request.body)
                let store = self.store
                return try Self.json(try await blocking { try store.revision(body, as: principal) })
            case Wire.Route.agentSelf:
                guard case .agent(let policy, _) = principal else { return Self.error(403, "only for an agent's key") }
                if policy.revoked { throw PullError.revoked }
                if policy.paused { throw PullError.agentPaused }
                let store = self.store
                let (today, zone, rules) = try await blocking { (try store.usage(of: policy.name), try store.timeZone(), try store.agentRules()) }
                return try Self.json(AgentSelf(name: policy.name, permissions: policy.permissions, scope: policy.scope, limits: policy.limits,
                                               today: today, timeZone: zone?.identifier, rules: rules))
            case Wire.Route.uploadTicket, Wire.Route.downloadTicket:
                guard let blobs else { return Self.error(404, "not found") }
                let body = try JSONDecoder().decode(BlobTicketRequest.self, from: request.body)
                return try Self.json(try await blobs.ticket(for: body.attachment, as: principal, uploading: request.path == Wire.Route.uploadTicket))
            case Wire.Route.noticeToken, Wire.Route.noticeTodo:
                guard let notices else { return Self.error(404, "not found") }
                return try await notices.route(request, caller: caller)
            default:
                return try await routeAdmin(request, caller: caller)
            }
        } catch PullError.revoked {
            return Self.error(403, "revoked")
        } catch PullError.updateRequired {
            return Self.error(426, "update Bureau")
        } catch PullError.agentPaused {
            return Self.error(423, "paused")
        } catch OpError.invalid where request.path == Wire.Route.history {
            return Self.error(400, "bad request body")
        } catch OpError.outOfScope {
            return Self.error(404, HistoryRequest.noRecord)
        } catch OpError.forbidden {
            return Self.error(403, "forbidden")
        } catch BlobError.notUploaded {
            return Self.error(404, BlobTicketRequest.notUploaded)
        } catch BlobError.full {
            return Self.error(507, BlobTicketRequest.storageFull)
        } catch let error as AuthError {
            if error == .badCode || (error == .notFound && request.path == Wire.Route.claim) { failed(ip) }
            return Self.error(error.status, error.message)
        } catch DecodingError.keyNotFound(let key, _) where !open && key.stringValue == "may" {
            return Self.error(400, "Update Bureau on this device to change what agents may do.")
        } catch is DecodingError {
            // No device of mine sends these without a token.
            if open { failed(ip) }
            return Self.error(400, "bad request body")
        } catch {
            return unavailable(request, error)
        }
    }

    /// Something failed here, such as the database: clients keep what they have and try again later.
    private func unavailable(_ request: BinaryHTTP.Request, _ error: Error) -> BinaryHTTP.Response {
        logger.error("sealed request failed", metadata: ["route": "\(request.path)", "error": "\(type(of: error))"])
        return Self.error(503, "internal error")
    }

    /// Registering and claiming: the two routes a device without a token can reach.
    private func routeOpen(_ request: BinaryHTTP.Request, ip: String) async throws -> BinaryHTTP.Response {
        let auth = self.auth
        switch request.path {
        case Wire.Route.register:
            let body = try JSONDecoder().decode(RegisterRequest.self, from: request.body)
            let response = try await blocking { try auth.register(body) }
            logger.info("device registered", metadata: ["device": "\(body.name)", "approved": "\(response.approved)"])
            return try Self.json(response)
        case Wire.Route.claim:
            let body = try JSONDecoder().decode(ClaimRequest.self, from: request.body)
            let response = try await blocking { try auth.claim(body) }
            if response.status == .approved { logger.info("device claimed its token", metadata: ["device": "\(response.name ?? "")"]) }
            return try Self.json(response)
        default:
            return Self.error(404, "not found")
        }
    }

    /// Managing devices and agents: owner devices only. An agent or a scoped device gets 403.
    private func routeAdmin(_ request: BinaryHTTP.Request, caller: AuthStore.Caller) async throws -> BinaryHTTP.Response {
        let adminRoutes: Set<String> = [Wire.Route.invite, Wire.Route.devices, Wire.Route.approve, Wire.Route.deny,
                                        Wire.Route.revokeDevice, Wire.Route.createAgentKey, Wire.Route.revokeAgent, Wire.Route.pauseAgent,
                                        Wire.Route.agentLimits, Wire.Route.agentAccess, Wire.Route.agentWeb,
                                        Wire.Route.agentSignInCode, Wire.Route.revokeSignIn]
        guard adminRoutes.contains(request.path) else { return Self.error(404, "not found") }
        guard caller.isOwner, let me = caller.deviceID else {
            return Self.error(403, "only a device with the whole library can manage devices")
        }
        let auth = self.auth, decoder = JSONDecoder(), body = request.body
        switch request.path {
        case Wire.Route.invite:
            return try Self.json(try await blocking { try auth.invite(by: me) })
        case Wire.Route.devices:
            let store = self.store, agentAddress = self.agentAddress
            return try Self.json(try await blocking {
                var all = try auth.list(caller: me)
                for i in all.agents.indices { all.agents[i].today = try store.usage(of: all.agents[i].name) }
                let isOn = auth.webIsOn
                (all.agentFeatures, all.agentWeb, all.agentAddress) = (3, agentAddress.map { _ in isOn }, isOn ? agentAddress : nil)
                return all
            })
        case Wire.Route.approve:
            let r = try decoder.decode(ApproveRequest.self, from: body)
            try await blocking { try auth.approve(r) }
            logger.info("device approved", metadata: ["device": "\(r.name ?? "")", "everything": "\(r.scope.everything)"])
        case Wire.Route.deny:
            let r = try decoder.decode(DenyRequest.self, from: body)
            try await blocking { try auth.deny(r.registration) }
        case Wire.Route.revokeDevice:
            let r = try decoder.decode(RevokeDeviceRequest.self, from: body)
            try await blocking { try auth.revoke(device: r.device, by: me) }
            logger.info("device revoked")
        case Wire.Route.createAgentKey:
            let r = try decoder.decode(CreateAgentKeyRequest.self, from: body)
            let key = try await blocking { try auth.createAgentKey(r) }
            logger.info("agent key made", metadata: ["agent": "\(r.name)"])
            return try Self.json(key)
        case Wire.Route.agentSignInCode:
            let r = try decoder.decode(AgentSignInCodeRequest.self, from: body)
            guard agentAddress != nil else { return Self.error(409, "this server has no address for agents on the web") }
            let code = try await blocking { try auth.signInCode(r) }
            logger.info("agent sign-in code made", metadata: ["agent": "\(r.name)"])
            return try Self.json(code)
        case Wire.Route.revokeSignIn:
            let r = try decoder.decode(RevokeSignInRequest.self, from: body)
            try await blocking { try auth.revoke(signIn: r.signIn, of: r.name) }
            logger.info("agent signed out", metadata: ["agent": "\(r.name)"])
        case Wire.Route.revokeAgent:
            let r = try decoder.decode(AgentNameRequest.self, from: body)
            try await blocking { try auth.revoke(agent: r.name) }
            logger.info("agent revoked", metadata: ["agent": "\(r.name)"])
        case Wire.Route.agentLimits:
            let r = try decoder.decode(AgentLimitsRequest.self, from: body)
            try await blocking { try auth.setLimits(agent: r.name, r.limits) }
        case Wire.Route.agentAccess:
            let r = try decoder.decode(AgentAccessRequest.self, from: body)
            try await blocking { try auth.setAccess(agent: r.name, permissions: r.permissions, scope: r.scope) }
            logger.info("agent access changed", metadata: ["agent": "\(r.name)"])
        case Wire.Route.agentWeb:
            let r = try decoder.decode(AgentWebRequest.self, from: body)
            guard agentAddress != nil || !r.on else { return Self.error(409, "this server has no address for agents on the web") }
            try await blocking { try auth.setWeb(r.on) }
            logger.notice("agents on the web: \(r.on ? "turned on" : "turned off")")
        case Wire.Route.pauseAgent:
            let r = try decoder.decode(PauseAgentRequest.self, from: body)
            try await blocking { try auth.setPaused(agent: r.name, r.paused) }
        default:
            return Self.error(404, "not found")
        }
        return try Self.json(Acknowledged())
    }

    static func tooMany(_ retryAfter: Int) -> BinaryHTTP.Response {
        var response = error(429, "slow down")
        response.headers.append((Wire.Header.retryAfter, String(retryAfter)))
        return response
    }

    static func json(_ value: some Encodable) throws -> BinaryHTTP.Response {
        BinaryHTTP.Response(status: 200, headers: [("content-type", "application/json")], body: try JSONEncoder().encode(value))
    }

    static func error(_ status: Int, _ message: String) -> BinaryHTTP.Response {
        BinaryHTTP.Response(status: status, headers: [("content-type", "application/json")],
                            body: (try? JSONEncoder().encode(WireError(error: message))) ?? Data())
    }
}

/// Runs blocking SQLite work off Swift's cooperative pool.
func blocking<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global().async { continuation.resume(with: Result { try body() }) }
    }
}
