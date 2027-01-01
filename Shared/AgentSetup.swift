import BureauCore
import BureauKit
import SwiftUI

/// One step of an agent's setup page in Settings › Agents.
struct AgentSetupStep: Identifiable, Equatable {
    enum Content: Equatable {
        /// Something to paste elsewhere, and whom it's for where that differs.
        case copy(String, for: String? = nil)
        /// Values to fill in by hand, each with a name.
        case fields([Field])
        /// Makes a code to type on the server's sign-in page.
        case signInCode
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

extension AgentInfo {
    var place: AgentPlace { remote ? .cloud : .mac }
}

extension AgentPlace {
    var title: String { self == .mac ? "On your Mac" : "In the cloud" }

    /// One line on where it runs, and who can read what it reads.
    var whereItRuns: String {
        switch self {
        case .mac: "Runs on your Mac. Sealed all the way to your server."
        case .cloud: "Runs in the cloud. Whoever runs it can read what it reads and writes here."
        }
    }

    /// Under the skills on its page: how it gets them.
    var aboutSkills: String {
        switch self {
        case .mac: "The setup command installs these in Claude Code and keeps them up to date. For another agent, copy one to where it keeps its instructions."
        case .cloud: "Your server gives an agent these when it connects, so there’s nothing to install. To have one elsewhere too, copy it as text, or use the zip that Claude takes under Customize › Skills."
        }
    }

    static let tool = "/Applications/Bureau.app/Contents/Helpers/bureau.app/Contents/MacOS/bureau"
    static let cloudIsOff = "It runs in the cloud, so it can’t connect until you allow that here."

    /// - Parameters:
    ///   - address: where agents on the web reach the server. nil: that's off.
    ///   - signsIn: whether apps can sign in there. An older server only takes a key.
    func steps(address: String?, signsIn: Bool) -> [AgentSetupStep] {
        switch self {
        case .mac:
            [AgentSetupStep(title: "Run one command", text: "Paste the one that fits in Terminal on your Mac. It saves the key in your Keychain and adds Bureau’s tools. Run it again any time to repair it.",
                            contents: [.copy("\(Self.tool) setup claude-code", for: "Claude Code"), .copy("\(Self.tool) setup other", for: "Any other, such as Codex, Cursor or a script")]),
             // After the command, whose own Copy would take the key off the clipboard.
             AgentSetupStep(title: "Paste its key", text: "When it asks for the key, copy it here and paste it there. Bureau doesn’t keep it.", contents: [.key(.link)])]
        case .cloud:
            (signsIn ? [
             AgentSetupStep(title: "Add Bureau to it", text: "In its settings, add a custom connector (also called a remote MCP server) with this name and address, and leave the rest as it is.",
                            contents: [.fields([.init(name: "Name", value: "Bureau"), .init(name: "Server URL", value: address ?? "", copies: true)])]),
             AgentSetupStep(title: "Sign it in", text: "It opens a page of your server that asks for a code. Make one here, copy it, and paste it there.", contents: [.signInCode]),
             AgentSetupStep(title: "Or give it a key", text: "Only if it can’t sign in, as with a script. Send the key like this.",
                            contents: [.fields([.init(name: "Sign-in method", value: "API key"), .init(name: "Send as", value: "Authorization: Bearer")]), .key(.bare)])
            ] : [
             AgentSetupStep(title: "Add Bureau to it", text: "In its settings, add a custom connector (also called a remote MCP server) and fill in these. If it has no such settings, start with the next step.",
                            contents: [.fields([.init(name: "Name", value: "Bureau"), .init(name: "Server URL", value: address ?? "", copies: true),
                                                .init(name: "Sign-in method", value: "API key"), .init(name: "Send as", value: "Authorization: Bearer")]),
                                       .key(.bare)])
            ]) + [
             AgentSetupStep(title: "Tell it about Bureau", text: "Paste this into a chat with it. \(signsIn ? "No code or key is in it: give those" : "The key isn’t in it: give that") only where it asks for \(signsIn ? "them" : "a key or a secret"), never in the chat.",
                            contents: [.copy("Use Bureau for my to-dos and notes. If you don’t have its tools yet, add it as a custom connector: a remote MCP server (streamable HTTP) at \(address ?? "")\(signsIn ? ". Sign in there with OAuth; I’ll enter the code it asks for. If you can’t, use" : " with") an API key sent as “Authorization: Bearer”\(signsIn ? ", and ask" : ". Ask") me for the key in a secure prompt, not in chat. Start each check-in with its catch_up tool, work on what I’ve given you there, and put anything I need to do in it.")])]
        }
    }
}

/// What the setup page says about whether an agent has got through.
enum AgentStanding: Equatable {
    case notSetUp, waiting, connected(Date), paused, noKey

    init(_ a: AgentInfo?) {
        self = if let a { a.paused ? .paused : a.hasWayIn ? a.lastUsed.map(Self.connected) ?? .waiting : a.codeUntil.map { $0 > .now } ?? false ? .waiting : .noKey } else { .notSetUp }
    }

    var text: String {
        switch self {
        case .notSetUp: "Not set up"
        case .waiting: "Waiting for its first call…"
        case .connected(let last): DeviceAdmin.lastSeen(last, prefix: "Connected. Last used")
        case .paused: "Paused. It can’t read or change anything."
        case .noKey: "It has no key or sign-in that works."
        }
    }

    /// In the list of them.
    var brief: String {
        switch self {
        case .notSetUp: "Not set up"
        case .waiting: "Waiting for its first call"
        case .connected(let last): DeviceAdmin.lastSeen(last, prefix: "Used")
        case .paused: "Paused"
        case .noKey: "Can’t connect"
        }
    }
}
