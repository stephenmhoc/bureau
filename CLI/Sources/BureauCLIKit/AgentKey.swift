import BureauKit
import Foundation

/// An agent's key and where to use it: from the environment, or from the Keychain.
public enum AgentKey {
    /// - `BUREAU_KEY`: the agent's key, `bur_…`. With `BUREAU_SERVER` (its address) and `BUREAU_SERVER_KEY` (its key
    ///   config, base64), nothing else is needed; without them, the server this Mac's CLI is connected to.
    /// - Otherwise the key saved for the agent named, or the one that fits: see `SavedAgents.pick`.
    public static func load(_ env: CLIEnvironment, agent: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Connection {
        #if canImport(Security)
        if let agent { return try SavedAgents(env).load(agent) }
        #else
        if agent != nil { throw CLIError.usage("Keys are saved only on a Mac. Here the agent is the one whose key is in BUREAU_KEY.") }
        #endif
        guard let key = environment["BUREAU_KEY"] else {
            #if canImport(Security)
            // What `bureau mcp` meant before there could be several.
            if let first = try? env.agentKeychain.load() { return first }
            return try SavedAgents(env).pick(environment)
            #else
            throw CLIError(.notConnected, "No agent key. Set BUREAU_KEY, with BUREAU_SERVER and BUREAU_SERVER_KEY.")
            #endif
        }
        return try connection(key: key, env, environment: environment)
    }

    public static func connection(key: String, _ env: CLIEnvironment, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Connection {
        guard key.range(of: #"\Abur_[A-Za-z0-9_-]{16,}\z"#, options: .regularExpression) != nil else {
            throw CLIError.usage("That isn't an agent key. One starts with bur_.")
        }
        let name = "agent"   // the server says who the key is
        if let server = environment["BUREAU_SERVER"], !server.isEmpty {
            guard let config = environment["BUREAU_SERVER_KEY"], !config.isEmpty else { throw CLIError.usage("BUREAU_SERVER needs BUREAU_SERVER_KEY, the server's key config.") }
            var link = URLComponents()
            (link.scheme, link.host) = ("bureau", "connect")
            let web = config.replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            // Checked as a setup link is, with a stand-in for the device token.
            link.queryItems = [.init(name: "u", value: server), .init(name: "k", value: web), .init(name: "t", value: "bud_x"), .init(name: "d", value: name)]
            do {
                var c = try Connection.parse(setupLink: link.string ?? "")
                c.token = key
                return c
            } catch { throw CLIError.usage("BUREAU_SERVER or BUREAU_SERVER_KEY isn't valid.") }
        }
        #if canImport(Security)
        let device: Connection?
        do { device = try env.keychain.load() } catch { throw CLIError.failure("Couldn't read this Mac's connection from the Keychain (\(error)).") }
        guard let device else { throw CLIError(.notConnected, "Which server? Run `bureau connect` first, or set BUREAU_SERVER and BUREAU_SERVER_KEY.") }
        return Connection(serverURL: device.serverURL, keyConfig: device.keyConfig, token: key, deviceName: name)
        #else
        throw CLIError(.notConnected, "Which server? Set BUREAU_SERVER and BUREAU_SERVER_KEY.")
        #endif
    }
}

#if canImport(Security)
public extension CLIEnvironment {
    /// The one key `bureau mcp key` saves, kept apart from the device's own connection.
    var agentKeychain: ConnectionKeychain { ConnectionKeychain(service: keychainService + ".agent") }
}
#endif
