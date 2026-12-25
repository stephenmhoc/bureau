#if canImport(Security)
import BureauKit
import Foundation
import LocalAuthentication
import Security

/// The agents whose keys are saved on this Mac, each under its own name, and the one that was saved before there could be
/// several.
public struct SavedAgents {
    let env: CLIEnvironment
    public init(_ env: CLIEnvironment) { self.env = env }

    private var service: String { env.agentKeychain.service }
    private func item(_ name: String) -> ConnectionKeychain { ConnectionKeychain(service: service, account: name) }

    /// Reads names only, which never asks the person for anything.
    public func names() -> [String] {
        var found: Set<String> = []
        // As `ConnectionKeychain` does: a signed build never looks in the login keychain, where anything of this user's could
        // have put one, and a build that isn't has only that.
        let probe: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service + ".probe",
                                    kSecAttrAccount as String: UUID().uuidString, kSecUseDataProtectionKeychain as String: true]
        let isDataProtection = SecItemDelete(probe as CFDictionary) != errSecMissingEntitlement
        do {
            let quiet = LAContext()
            quiet.interactionNotAllowed = true
            var q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrSynchronizable as String: false,
                                    kSecMatchLimit as String: kSecMatchLimitAll, kSecReturnAttributes as String: true]
            if isDataProtection { q[kSecUseDataProtectionKeychain as String] = true } else { q[kSecUseAuthenticationContext as String] = quiet }
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
            found.formUnion(items.compactMap { $0[kSecAttrAccount as String] as? String })
        }
        if found.remove(env.agentKeychain.account) != nil, let account = Optional(env.agentKeychain.account) {
            // One that can't be read is still there, and loading it says why it can't.
            found.insert((try? env.agentKeychain.load())?.deviceName ?? account)
        }
        return found.sorted()
    }

    public func load(_ name: String) throws -> Connection {
        do {
            if let saved = try item(name).load() { return saved }
            if let first = try env.agentKeychain.load(), first.deviceName == name { return first }
        } catch { throw CLIError.failure("The key of \(name) couldn't be read from the Keychain (\(error)). Run `bureau setup` for it again.") }
        let all = names()
        throw CLIError(.notConnected, "No key is saved for an agent called \(name). " + (all.isEmpty ? "The owner can save one with `bureau setup`." : "Saved: \(all.joined(separator: ", "))."))
    }

    public func save(_ c: Connection) throws {
        do {
            try item(c.deviceName).save(c)
            if let first = try? env.agentKeychain.load(), first.deviceName == c.deviceName, c.deviceName != env.agentKeychain.account { try env.agentKeychain.delete() }
        } catch { throw CLIError.failure("Couldn't save the key in the Keychain (\(error)).") }
    }

    /// Whether there was one.
    public func remove(_ name: String) throws -> Bool {
        let had = names().contains(name)
        do {
            try item(name).delete()
            if let first = try? env.agentKeychain.load(), first.deviceName == name { try env.agentKeychain.delete() }
        } catch { throw CLIError.failure("Couldn't remove the key from the Keychain (\(error)).") }
        return had
    }

    /// What each agent that says it's running a command is called here, unless its owner chose another name.
    private static let kinds: [(name: String, variables: [String])] = [
        ("claude-code", ["CLAUDECODE"]), ("codex", ["CODEX_THREAD_ID", "CODEX_CI", "CODEX_SANDBOX"]), ("gemini", ["GEMINI_CLI"]),
        ("cursor", ["CURSOR_AGENT"]), ("antigravity", ["ANTIGRAVITY_AGENT"]), ("opencode", ["OPENCODE"]),
    ]

    /// The one running this, or the only one there is. Never a guess between several.
    public func pick(_ environment: [String: String]) throws -> Connection {
        let all = names()
        guard !all.isEmpty else {
            throw CLIError(.notConnected, "An agent is running this, and none has a key here. It can't act as the owner: ask them to set it up in Bureau's Settings › Agents.")
        }
        if all.count == 1 { return try load(all[0]) }
        let running = Self.kinds.filter { $0.variables.contains { !(environment[$0] ?? "").isEmpty } }.map(\.name).filter(all.contains)
        // One agent may have started another, and then both say so.
        guard running.count == 1 else { throw CLIError.usage("Several agents have keys here: \(all.joined(separator: ", ")). Say which you are with --agent <name>.") }
        return try load(running[0])
    }
}
#endif
