import BureauCore
import Foundation

/// Adding, approving and revoking devices and agent keys. `register` and `claim` work with a token-less client; the
/// rest need an owner device's token.
extension SealedClient {
    /// Makes a single-use setup code for a new device. Owner devices only.
    public func invite() async throws -> InviteResponse {
        try await call(Wire.Route.invite, InviteRequest())
    }

    /// Registers this device with a setup code. Needs no token.
    public func register(_ request: RegisterRequest) async throws -> RegisterResponse {
        try await call(Wire.Route.register, request)
    }

    /// Asks whether the registration has been approved. Needs no token.
    public func claim(_ request: ClaimRequest) async throws -> ClaimResponse {
        try await call(Wire.Route.claim, request)
    }

    public func devices() async throws -> DeviceListResponse {
        try await call(Wire.Route.devices, DeviceListRequest())
    }

    public func approve(_ request: ApproveRequest) async throws {
        let _: Acknowledged = try await call(Wire.Route.approve, request)
    }

    public func deny(registration: UUID) async throws {
        let _: Acknowledged = try await call(Wire.Route.deny, DenyRequest(registration: registration))
    }

    public func revoke(device: UUID) async throws {
        let _: Acknowledged = try await call(Wire.Route.revokeDevice, RevokeDeviceRequest(device: device))
    }

    public func createAgentKey(_ request: CreateAgentKeyRequest) async throws -> AgentKeyResponse {
        try await call(Wire.Route.createAgentKey, request)
    }

    public func revoke(agent name: String) async throws {
        let _: Acknowledged = try await call(Wire.Route.revokeAgent, AgentNameRequest(name: name))
    }

    /// Makes a single-use code for signing an app in as this agent, on the server's own page.
    public func signInCode(_ request: AgentSignInCodeRequest) async throws -> InviteResponse {
        try await call(Wire.Route.agentSignInCode, request)
    }

    /// Signs one app out. The agent's key and its other sign-ins stay.
    public func revoke(signIn: UUID, of name: String) async throws {
        let _: Acknowledged = try await call(Wire.Route.revokeSignIn, RevokeSignInRequest(name: name, signIn: signIn))
    }

    /// Counts from the next op on: what the agent has used today still counts.
    public func setLimits(agent name: String, _ limits: AgentLimits) async throws {
        let _: Acknowledged = try await call(Wire.Route.agentLimits, AgentLimitsRequest(name: name, limits: limits))
    }

    /// What it may do and see, from its next request on.
    public func setAccess(agent name: String, permissions: [Permission], scope: Scope) async throws {
        let _: Acknowledged = try await call(Wire.Route.agentAccess, AgentAccessRequest(name: name, permissions: permissions, scope: scope))
    }

    public func setPaused(agent name: String, _ paused: Bool) async throws {
        let _: Acknowledged = try await call(Wire.Route.pauseAgent, PauseAgentRequest(name: name, paused: paused))
    }

    /// Whether agents on the web can get in at all, from now on.
    public func setAgentWeb(_ on: Bool) async throws {
        let _: Acknowledged = try await call(Wire.Route.agentWeb, AgentWebRequest(on: on))
    }
}
