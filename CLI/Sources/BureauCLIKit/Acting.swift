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

    /// The agent named, or whose key is in `BUREAU_KEY` (even wrongly: then this throws), or that's running this. An agent
    /// never gets my key, whether its own is missing, can't be read or can't be told from another's.
    public static func now(_ env: CLIEnvironment, agent: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) throws -> Acting {
        #if canImport(Security)
        if let agent { return .agent(try SavedAgents(env).load(agent)) }
        if environment["BUREAU_KEY"] == nil {
            guard runsUnderAnAgent(environment) else { return .owner }
            return .agent(try SavedAgents(env).pick(environment))
        }
        #else
        if agent != nil { throw CLIError.usage("Keys are saved only on a Mac. Here the agent is the one whose key is in BUREAU_KEY.") }
        #endif
        return .agent(try AgentKey.load(env, environment: environment))
    }
}
