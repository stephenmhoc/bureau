import BureauCore
import BureauKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation
import Observation

/// The devices and agents that can reach the server, registrations waiting for approval, and what can be done about
/// them, for Settings › Devices and Settings › Agents. Only an owner device (one with the whole library) may manage them; the server
/// enforces that, and `error` says so when it refuses.
@MainActor
@Observable
final class DeviceAdmin {
    private(set) var list: DeviceListResponse?
    private(set) var error: String?
    /// While a new device is being added, its registration should show up soon.
    @ObservationIgnored var isAdding = false
    /// Times something was changed from here, so an answer from before a change isn't taken for what there is now.
    @ObservationIgnored private var changes = 0
    /// What was last chosen for an agent, by its name, until the server has answered.
    @ObservationIgnored private var choosing: [String: AgentAccess] = [:]
    /// What the server is known to give those.
    @ObservationIgnored private var given: [String: AgentAccess] = [:]
    @ObservationIgnored private var sending: [String: Task<Void, Error>] = [:]
    /// Why an agent's last change didn't get through, by its name, for a page opened after the one it was made on.
    private(set) var refused: [String: String] = [:]

    init(list: DeviceListResponse? = nil) { self.list = list }

    var pending: [PendingDeviceInfo] { list?.pending ?? [] }

    /// Asks again every few seconds, so a device registering elsewhere shows up for approval.
    func watch(_ app: AppModel) async {
        (list, error) = (nil, nil)
        guard app.hasDevices else { return }
        while !Task.isCancelled, let wait = await reload(app) {
            try? await Task.sleep(for: max(wait, .seconds(isAdding ? 2 : 5)))
        }
    }

    /// Returns how long to leave the server alone at least, or nil when asking again won't change its answer.
    @discardableResult
    func reload(_ app: AppModel) async -> Duration? {
        #if DEBUG
        if app.connection == nil, app.hasDevices { list = list ?? SampleData.devices; return nil }
        #endif
        do {
            let before = changes
            var fresh = try await app.adminClient().devices()
            error = nil
            // Something changed meanwhile, and this may be from before it.
            guard before == changes else { return .zero }
            for (name, access) in choosing { fresh.give(access, to: name) }
            if fresh != list { list = fresh }
            return .zero
        } catch is CancellationError {
            return nil
        } catch {
            // Closing the screen cancels the request under way, which is nothing to report.
            if Task.isCancelled { return nil }
            self.error = Self.describe(error)
            switch error {
            case SealedClient.Failure.server(let status, _) where status == 401 || status == 403: return nil
            case SealedClient.Failure.rateLimited(let after): return .seconds(after ?? 30)
            default: return .zero
            }
        }
    }

    func approve(_ p: PendingDeviceInfo, name: String, scope: Scope, _ app: AppModel) async throws {
        try await app.adminClient().approve(ApproveRequest(registration: p.id, scope: scope, name: name))
        changes += 1
        await reload(app)
    }

    func decline(_ p: PendingDeviceInfo, _ app: AppModel) async throws {
        try await app.adminClient().deny(registration: p.id)
        changes += 1
        await reload(app)
    }

    func decline(_ p: PendingDeviceInfo, _ app: AppModel) {
        run(app) { try await $0.deny(registration: p.id); self.list?.pending.removeAll { $0.id == p.id } }
    }
    func revoke(_ d: DeviceInfo, _ app: AppModel) {
        run(app) { try await $0.revoke(device: d.id); self.list?.devices.removeAll { $0.id == d.id } }
    }
    func revoke(_ a: AgentInfo, _ app: AppModel) {
        run(app) { try await $0.revoke(agent: a.name); self.list?.agents.removeAll { $0.name == a.name } }
    }

    func setLimits(_ limits: AgentLimits, of a: AgentInfo, _ app: AppModel) async throws {
        try await app.adminClient().setLimits(agent: a.name, limits)
        changed(a) { $0.limits = limits }
        await reload(app)
    }

    /// Whether the server knows what Settings › Agents asks of it.
    var canMakeAgents: Bool { list?.agentFeatures != nil }

    /// Whether apps can sign in for agents in the cloud.
    var canSignIn: Bool { list?.agentFeatures ?? 0 >= 2 && list?.agentAddress != nil }

    /// Makes an agent that's in the cloud, if it's new, and a code for signing an app in as it.
    func makeSignInCode(_ name: String, _ access: AgentAccess, _ app: AppModel) async throws -> InviteResponse {
        let permissions = access.permissions.sorted { $0.rawValue < $1.rawValue }
        // As for a key.
        try await sending[name]?.value
        let old = list?.agents.first { $0.name == name }
        let made = try await app.adminClient().signInCode(AgentSignInCodeRequest(name: name, permissions: old?.permissions ?? permissions, scope: old?.scope ?? access.scope,
                                                                                 limits: old == nil ? AgentAccess.limits : nil))
        if let old { changed(old) { $0.codeUntil = made.expiresAt } } else {
            changes += 1
            var new = AgentInfo(name: name, scope: access.scope, permissions: permissions, paused: false, createdAt: .now, lastUsed: nil, keys: 0, expiresAt: nil,
                                limits: AgentAccess.limits, remote: true)
            new.codeUntil = made.expiresAt
            list?.agents.append(new)
        }
        Task { await reload(app) }
        return made
    }

    func signOut(_ s: AgentSignIn, of a: AgentInfo, _ app: AppModel) {
        run(app) { try await $0.revoke(signIn: s.id, of: a.name); self.changed(a) { $0.signIns.removeAll { $0.id == s.id } } }
    }

    /// Makes an agent, or a new key for one, in place of those it had. The key is returned once: show it, and keep it nowhere.
    func makeKey(_ name: String, _ place: AgentPlace, _ access: AgentAccess, _ app: AppModel) async throws -> String {
        let permissions = access.permissions.sorted { $0.rawValue < $1.rawValue }
        // A new key has to ask for what the agent has.
        try await sending[name]?.value
        let old = list?.agents.first { $0.name == name }
        let made = try await app.adminClient().createAgentKey(CreateAgentKeyRequest(
            name: name, permissions: old?.permissions ?? permissions, scope: old?.scope ?? access.scope,
            limits: old == nil ? AgentAccess.limits : nil, remote: old?.remote ?? (place == .cloud), replaces: true))
        // There from now on, so a choice made next is sent to it and not kept for later.
        if let old { changed(old) { ($0.keys, $0.expiresAt, $0.lastUsed) = (1, nil, $0.signIns.compactMap(\.lastUsed).max()) } } else {
            changes += 1
            list?.agents.append(AgentInfo(name: name, scope: access.scope, permissions: permissions, paused: false, createdAt: .now,
                                          lastUsed: nil, keys: 1, expiresAt: nil, limits: AgentAccess.limits, remote: place == .cloud))
        }
        // Not waited for: the key is shown once, and I may be on my way to paste it.
        Task { await reload(app) }
        return made.key
    }

    /// In the list at once, so a page left and opened again shows it, and sent after what was chosen before, whichever page that was on.
    func setAccess(_ access: AgentAccess, of a: AgentInfo, _ app: AppModel) async throws {
        try await setAccess(access, of: a) { try await app.adminClient().setAccess(agent: a.name, permissions: $0, scope: $1) }
        await reload(app)
    }

    func setAccess(_ access: AgentAccess, of a: AgentInfo, send: @escaping ([Permission], Scope) async throws -> Void) async throws {
        let name = a.name, before = sending[name]
        if before == nil { given[name] = list?.agents.first { $0.name == name }.map { AgentAccess($0.permissions, $0.scope) } }
        (choosing[name], refused[name]) = (access, nil)
        show(access, name)
        let mine = Task {
            _ = await before?.result
            try await send(access.permissions.sorted { $0.rawValue < $1.rawValue }, access.scope)
            given[name] = access
        }
        sending[name] = mine
        let result = await mine.result
        // The last one chosen settles what shows.
        if sending[name] == mine {
            (sending[name], choosing[name]) = (nil, nil)
            if let had = given.removeValue(forKey: name) { show(had, name) }
            if case .failure(let error) = result { refused[name] = Self.describe(error) }
        }
        try result.get()
    }

    private func show(_ access: AgentAccess, _ name: String) {
        changes += 1
        list?.give(access, to: name)
    }

    /// The server has it, so it shows, even if asking again fails just now or an answer from before is still on its way.
    private func changed(_ a: AgentInfo, _ change: (inout AgentInfo) -> Void) {
        changes += 1
        if let i = list?.agents.firstIndex(where: { $0.name == a.name }) { change(&list!.agents[i]) }
    }

    /// Lets agents on the web in, or none of them, at once.
    func setWeb(_ on: Bool, _ app: AppModel) async throws {
        try await app.adminClient().setAgentWeb(on)
        // As in `changed`.
        changes += 1
        list?.agentWeb = on
        if !on { list?.agentAddress = nil }
        await reload(app)
    }

    func setPaused(_ paused: Bool, _ a: AgentInfo, _ app: AppModel) {
        run(app) { try await $0.setPaused(agent: a.name, paused); self.changed(a) { $0.paused = paused } }
    }

    private func run(_ app: AppModel, _ action: @escaping (SealedClient) async throws -> Void) {
        Task {
            do { try await action(app.adminClient()); changes += 1; await reload(app) } catch { self.error = Self.describe(error) }
        }
    }

    static func describe(_ error: Error) -> String {
        switch error {
        case SealedClient.Failure.server(let status, let message) where status == 403:
            message == "only a device with the whole library can manage devices"
                ? "Only a device with your whole library can manage devices. Use one of those."
                : "The server refused: \(message ?? "forbidden")."
        case SealedClient.Failure.server(_, let message): "The server refused: \(message ?? "unknown error")."
        case SealedClient.Failure.rateLimited: "The server asked Bureau to slow down. Try again in a moment."
        default: "Can't reach the server."
        }
    }

    /// Why an approval didn't go through.
    static func describeApproval(_ error: Error) -> String {
        switch error {
        case SealedClient.Failure.server(let status, _) where status == 409: "Another device already has that name."
        case SealedClient.Failure.server(let status, _) where status == 404: "This registration lapsed. Ask the device to start again."
        default: describe(error)
        }
    }

    static func scopeText(_ scope: Scope, in library: Library?) -> String {
        if scope.everything { return "Whole library" }
        let s = library?.snapshot
        var parts = scope.areas.compactMap { id in s?.homeTitle(project: nil, area: id) }.sorted()
        parts += scope.projects.compactMap { id in s?.projects.first { $0.id == id }?.title }.sorted()
        let unknown = scope.areas.count + scope.projects.count - parts.count
        if unknown > 0 { parts.append(unknown == 1 ? "1 other list" : "\(unknown) other lists") }
        if scope.journal { parts.append("Agent Notes") }
        if scope.unfiled { parts.append("Unfiled") }
        return parts.isEmpty ? "Nothing" : parts.joined(separator: ", ")
    }

    static func symbol(_ platform: DevicePlatform?) -> String {
        switch platform {
        case .mac: "laptopcomputer"
        case .iphone: "iphone"
        case .cli: "terminal"
        case nil: "desktopcomputer"
        }
    }

    static func lastSeen(_ date: Date?, prefix: String = "Last seen") -> String {
        guard let date else { return "Never connected" }
        if Date().timeIntervalSince(date) < 120 { return "\(prefix) just now" }
        return "\(prefix) " + date.formatted(.relative(presentation: .named))
    }
}

private extension DeviceListResponse {
    mutating func give(_ access: AgentAccess, to name: String) {
        guard let i = agents.firstIndex(where: { $0.name == name }), AgentAccess(agents[i].permissions, agents[i].scope) != access else { return }
        (agents[i].permissions, agents[i].scope) = (access.permissions.sorted { $0.rawValue < $1.rawValue }, access.scope)
    }
}

enum VerificationCode {
    /// `123 456`.
    static func display(_ code: String) -> String { code.count == 6 ? code.prefix(3) + " " + code.suffix(3) : code }
    static func spoken(_ code: String) -> String { "Code " + code.map(String.init).joined(separator: " ") }
}

/// What an approved device gets, as it's being chosen.
struct ScopeChoice {
    var everything = true
    var areas: Set<UUID> = []
    var projects: Set<UUID> = []
    var journal = false
    var unfiled = false

    var scope: Scope { everything ? .all : Scope(areas: areas, projects: projects, journal: journal, unfiled: unfiled) }

    /// Open projects not already covered by a chosen area.
    func projects(in s: LibrarySnapshot) -> [Project] {
        s.projects.filter { $0.isOpen && ($0.area.map { !areas.contains($0) } ?? true) }
    }

    var unfiledNote: String {
        areas.isEmpty && projects.isEmpty
            ? "Without Unfiled or a list, nothing made on this device can sync."
            : "Without Unfiled, this device doesn't get your Inbox, and new to-dos made on it with no list go to its first list instead."
    }
}

/// QR codes for setup links, drawn by Core Image.
enum QRCode {
    private static let context = CIContext()

    static func image(for text: String, scale: CGFloat = 8) -> CGImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) else { return nil }
        return context.createCGImage(output, from: output.extent)
    }
}
