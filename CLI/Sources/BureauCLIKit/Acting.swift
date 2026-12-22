import BureauKit
import Foundation

/// Whose key a command uses. An agent with a shell on my Mac could otherwise act as me through this CLI, without its
/// limits and with nothing to review. This keeps an agent that runs `bureau` in the usual way to its own key. It
/// isn't a security boundary: a process running as me can clear its environment, or read what I can.
public enum Acting: Sendable {
    case owner
    case agent(Connection)

    /// Set by the agents I know of in the commands they run.
    public static let agentVariables = ["CLAUDECODE", "AI_AGENT", "CODEX_THREAD_ID", "CODEX_CI", "CODEX_SANDBOX", "GEMINI_CLI", "CURSOR_AGENT",
                                        "ANTIGRAVITY_AGENT", "OPENCODE"]

    public static func runsUnderAnAgent(_ environment: [String: String]) -> Bool {
        agentVariables.contains { !(environment[$0] ?? "").isEmpty }
    }

    /// The agent, when `BUREAU_KEY` is set (even wrongly: then this throws), or when a key is saved for one and an
    /// agent is running this. Never falls back to my key when an agent's can't be read.
    public static func now(_ env: CLIEnvironment, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Acting {
        #if canImport(Security)
        if environment["BUREAU_KEY"] == nil {
            guard runsUnderAnAgent(environment) else { return .owner }
            do {
                guard let saved = try env.agentKeychain.load() else { return .owner }
                return .agent(saved)
            } catch { throw CLIError.failure("An agent is running this, and its key couldn't be read from the Keychain (\(error)).") }
        }
        #endif
        return .agent(try AgentKey.load(env, environment: environment))
    }
}
