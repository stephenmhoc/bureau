import BureauCore
import BureauKit
import SwiftUI

/// One step of an agent's setup page in Settings › Agents.
struct AgentSetupStep: Identifiable, Equatable {
    enum Content: Equatable {
        /// Something to paste elsewhere.
        case copy(String)
        /// Values to fill in by hand, each with a name.
        case fields([Field])
        /// Makes the key and copies it, once.
        case key(KeyForm)
    }
    struct Field: Equatable { var name: String, value: String, copies = false }
    /// The key by itself, or with the server's address and key config, for `bureau setup`.
    enum KeyForm: Equatable { case bare, link }

    var title: String
    var text: String
    var contents: [Content]
    var id: String { title }
}

extension AgentKind {
    /// The name the server knows it by, for the first of its kind.
    var agentName: String { self == .other ? "agent" : rawValue }

    /// One line on where it runs, and who can read what it reads.
    var whereItRuns: String {
        switch self {
        case .claudeCode: "Runs on your Mac. Sealed all the way to your server."
        case .claudeDuet: "Runs in Anthropic’s cloud, through your Claude account."
        case .muse: "Runs in Meta’s cloud."
        case .other: "Runs where you set it up, such as Codex, Cursor or a script."
        }
    }

    /// Shown before a key is made for one that runs in a cloud.
    var whoCanRead: String? {
        switch self {
        case .claudeDuet: "Anthropic can read what Duet reads and writes here."
        case .muse: "Meta can read what Muse reads and writes here."
        case .claudeCode, .other: nil
        }
    }

    /// Instead of the steps, for one that runs in a cloud while the server's address for them is off.
    var addressIsOff: String {
        "\(title) isn’t on your Mac, so it needs a web address for your server. That address is off, so nothing outside your own devices can get in. You turn it on at the server, through Tailscale, and then the steps show here."
    }

    /// Under the skills on its page: how it gets them.
    var aboutSkills: String {
        switch self {
        case .claudeCode: "The setup command installs these and keeps them up to date. To install them again, on your Mac, in Terminal:"
        case .claudeDuet: "Your server gives Duet these when it connects, so there’s nothing to install. To have them in your other Claude chats too, save them, then in Claude open Customize › Skills, click Add and choose Upload skill."
        case .muse: "Your server gives Muse these when it connects, so there’s nothing to install. You can also paste one into a chat."
        case .other: "Your server gives an agent these when it asks. You can also paste one where the agent keeps its instructions."
        }
    }

    static let tool = "/Applications/Bureau.app/Contents/Helpers/bureau.app/Contents/MacOS/bureau"

    /// - Parameter address: where agents on the web reach the server. nil: that's off.
    func steps(address: String?) -> [AgentSetupStep] {
        switch self {
        case .claudeCode:
            [AgentSetupStep(title: "Run one command", text: "Paste this in Terminal on your Mac. It sets up everything: it saves the key in your Keychain, adds Bureau’s tools to Claude Code, and installs its skills. Run it again any time to repair it.",
                            contents: [.copy("\(Self.tool) setup claude-code")]),
             // After the command, whose own Copy would take the key off the clipboard.
             AgentSetupStep(title: "Paste its key", text: "When it asks for the key, copy it here and paste it there. Bureau doesn’t keep it.", contents: [.key(.link)])]
        case .claudeDuet:
            [AgentSetupStep(title: "Add Bureau as a connector", text: "In Claude, open Customize › Connectors, click +, then Add custom connector. Fill in:",
                            contents: [.fields([.init(name: "Name", value: "Bureau"), .init(name: "Server URL", value: address ?? "", copies: true),
                                                .init(name: "Sign-in method", value: "API key"), .init(name: "Send as", value: "Authorization: Bearer")]),
                                       .key(.bare)]),
             AgentSetupStep(title: "Tell Duet about it", text: "Paste this into a chat with Duet.",
                            contents: [.copy("Use Bureau for my to-dos and notes. Start each check-in with its catch_up tool, work on what I’ve given you there, and put anything I need to do in it.")])]
        case .muse:
            [AgentSetupStep(title: "Ask Muse to connect", text: "Paste this into a chat in the Muse app. Muse builds its own connectors, so its screens may differ from these steps.",
                            contents: [.copy("Build a custom connector called Bureau for this remote MCP server (streamable HTTP): \(address ?? "")\nIt uses an API key, sent as “Authorization: Bearer”. Ask me for the key in your secure prompt, not in chat. Then list its tools, call catch_up, and save how to use it as a skill.")]),
             AgentSetupStep(title: "Give it the key", text: "Paste it only into Muse’s secure prompt, never into the chat.", contents: [.key(.bare)])]
        case .other:
            [AgentSetupStep(title: "Run one command", text: "Paste this in Terminal on your Mac. It sets up both ways in: the bureau command, for an agent that can run commands, and Bureau’s tools, with what to add to the agent’s own settings.",
                            contents: [.copy("\(Self.tool) setup other")]),
             AgentSetupStep(title: "Paste its key", text: "When it asks for the key, copy it here and paste it there. Bureau doesn’t keep it.", contents: [.key(.link)])]
        }
    }
}

/// What the setup page says about whether an agent has got through.
enum AgentStanding: Equatable {
    case notSetUp, waiting, connected(Date), paused, noKey

    init(_ a: AgentInfo?) {
        self = if let a { a.paused ? .paused : a.keys == 0 ? .noKey : a.lastUsed.map(Self.connected) ?? .waiting } else { .notSetUp }
    }

    var text: String {
        switch self {
        case .notSetUp: "Not set up"
        case .waiting: "Waiting for its first call…"
        case .connected(let last): DeviceAdmin.lastSeen(last, prefix: "Connected. Last used")
        case .paused: "Paused. It can’t read or change anything."
        case .noKey: "Its key has expired."
        }
    }
}
