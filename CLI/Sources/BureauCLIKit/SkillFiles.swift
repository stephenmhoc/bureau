#if canImport(CryptoKit)
import BureauKit
import CryptoKit
import Foundation

/// Bureau's skills as files, where an agent on this Mac looks for them. The last line of each says who put it there and
/// what it held, so one that was changed, or isn't Bureau's, is left alone.
public struct SkillFiles: Sendable {
    public enum State: String, Sendable { case missing, current, outdated, edited, foreign, failed }

    public let folder: URL, tool: String, agent: String

    public init(folder: URL, tool: String, agent: String) { (self.folder, self.tool, self.agent) = (folder, tool, agent) }

    public func file(_ id: String) -> URL { folder.appending(path: id, directoryHint: .isDirectory).appending(path: "SKILL.md") }

    private static let start = "<!-- From Bureau, which keeps it up to date unless you change it. "

    /// The text as it's written here: with this CLI's own path and the agent's own name.
    func text(_ skill: AgentSkill) -> String {
        let path = ClaudeCode.quoted([tool])
        let body = skill.text.replacing(AgentSkill.tool, with: path).replacing("--agent " + AgentSkill.agent, with: "--agent " + agent)
        let whole = body.hasSuffix("\n") ? body : body + "\n"
        return whole + Self.start + "\(agent) \(Self.sum(whole)) \(tool) -->\n"
    }

    private static func sum(_ text: String) -> String { SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined() }

    /// Who a file was written for and by which copy of the CLI, if it's Bureau's; and whether it's as it was written.
    static func read(_ text: String) -> (agent: String, tool: String, isEdited: Bool)? {
        guard let mark = text.range(of: start, options: .backwards) else { return nil }
        let rest = text[mark.upperBound...]
        guard let end = rest.range(of: " -->") else { return nil }
        let parts = rest[..<end.lowerBound].split(separator: " ", maxSplits: 2)
        guard parts.count == 3 else { return nil }
        let isWhole = text[end.upperBound...].allSatisfy(\.isWhitespace) && sum(String(text[..<mark.lowerBound])) == parts[1]
        return (String(parts[0]), String(parts[2]), !isWhole)
    }

    public func state(_ skill: AgentSkill) -> State {
        let file = file(skill.id)
        // A link leads to where the owner keeps it, and writing would put a file in its place.
        if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return .foreign }
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let now = try? String(contentsOf: file, encoding: .utf8), let was = Self.read(now) else { return .foreign }
        if was.isEdited { return .edited }
        return now == text(skill) ? .current : .outdated
    }

    /// Writes it unless what's there isn't Bureau's or was changed. What it found there before.
    public func install(_ skill: AgentSkill) throws -> State {
        let state = state(skill), file = file(skill.id)
        guard state == .missing || state == .outdated else { return state }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text(skill).utf8).write(to: file, options: .atomic)
        return state
    }

    /// Deletes it unless it isn't Bureau's or was changed, and its folder if nothing else is in it.
    public func remove(_ id: String) throws -> State {
        let file = file(id)
        if (try? file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true { return .foreign }
        guard FileManager.default.fileExists(atPath: file.path) else { return .missing }
        guard let now = try? String(contentsOf: file, encoding: .utf8), let was = Self.read(now), was.agent == agent else { return .foreign }
        if was.isEdited { return .edited }
        try FileManager.default.removeItem(at: file)
        let parent = file.deletingLastPathComponent()
        if (try? FileManager.default.contentsOfDirectory(atPath: parent.path))?.isEmpty == true { try? FileManager.default.removeItem(at: parent) }
        return .current
    }

    /// Brings what this copy of the CLI installed for this agent up to its own version. It adds nothing, so one that was
    /// deleted stays deleted, and two copies of the CLI don't write over each other.
    public func refresh() {
        for skill in AgentSkill.all where state(skill) == .outdated {
            guard let now = try? String(contentsOf: file(skill.id), encoding: .utf8), let was = Self.read(now), was.agent == agent, was.tool == tool else { continue }
            _ = try? install(skill)
        }
    }

    /// Whether a model finds them all as files, so needn't be told of them again.
    public var hasAll: Bool { hasCore && AgentSkill.all.allSatisfy { [.current, .edited].contains(state($0)) } }

    public var hasCore: Bool {
        guard let now = try? String(contentsOf: file(AgentSkill.all[0].id), encoding: .utf8) else { return false }
        return Self.read(now)?.agent == agent
    }
}
#endif
