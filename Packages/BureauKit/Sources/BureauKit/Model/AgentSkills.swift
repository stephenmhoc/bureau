import Foundation

/// A skill Bureau brings for agents: what teaches one when and how to use Bureau. The CLI installs them for Claude Code,
/// and Settings › Agents hands them over for the rest. One source for all: `AgentSkill.all`.
public struct AgentSkill: Sendable, Identifiable, Hashable {
    /// The folder's name, and what it's called by: `/bureau-plan-day`.
    public var id: String
    public var title: String
    /// One line for the owner.
    public var summary: String
    /// The whole SKILL.md, with its front matter.
    public var text: String

    public init(id: String, title: String, summary: String, text: String) { (self.id, self.title, self.summary, self.text) = (id, title, summary, text) }

    /// The text without its front matter, for an agent that's given it rather than finding it as a file.
    public var instructions: String {
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex) else { return text }
        return text[end.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// For one that has only the tools: without how to run the command, which it can't.
    public var instructionsForTools: String {
        guard let start = instructions.range(of: "## How to reach it\n"), let end = instructions.range(of: "## Habits\n", range: start.upperBound..<instructions.endIndex) else { return instructions }
        return instructions.replacingCharacters(in: start.lowerBound..<end.lowerBound, with: "")
    }

    /// Where the CLI is on a Mac with Bureau in Applications, and the agent the texts are written for. Installing one for
    /// another agent, or from elsewhere, puts its own in their place.
    public static let tool = "/Applications/Bureau.app/Contents/Helpers/bureau.app/Contents/MacOS/bureau", agent = "claude-code"

    /// Written for another agent, whose name its commands then give.
    public func written(for name: String) -> AgentSkill {
        var skill = self
        skill.text = text.replacing("--agent " + Self.agent, with: "--agent " + name)
        return skill
    }

    /// `<id>.zip` with `<id>/SKILL.md` in it, which is how Claude's own settings take a skill.
    public var archive: Data { ZipArchive.stored([("\(id)/SKILL.md", Data(text.utf8))]) }
}

/// A zip without compression, enough for a few text files.
enum ZipArchive {
    static func stored(_ files: [(name: String, data: Data)]) -> Data {
        var out = Data(), directory = Data()
        func put(_ v: some FixedWidthInteger, in d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        for f in files {
            let name = Data(f.name.utf8), start = UInt32(out.count), size = UInt32(f.data.count)
            // UTF-8 names; no compression; 1 January 2026, so the same skill always makes the same file.
            var shared = Data()
            for v in [20, 0x0800, 0, 0, 0x5C21] as [UInt16] { put(v, in: &shared) }
            for v in [crc32(f.data), size, size] { put(v, in: &shared) }
            put(UInt16(name.count), in: &shared)
            put(UInt16(0), in: &shared)
            put(UInt32(0x0403_4B50), in: &out)
            out += shared + name + f.data
            put(UInt32(0x0201_4B50), in: &directory)
            put(UInt16(20), in: &directory)
            directory += shared
            for v in [0, 0, 0] as [UInt16] { put(v, in: &directory) }
            put(UInt32(0), in: &directory)
            put(start, in: &directory)
            directory += name
        }
        let start = UInt32(out.count)
        out += directory
        put(UInt32(0x0605_4B50), in: &out)
        for v in [0, 0, UInt16(files.count), UInt16(files.count)] as [UInt16] { put(v, in: &out) }
        put(UInt32(directory.count), in: &out)
        put(start, in: &out)
        put(UInt16(0), in: &out)
        return out
    }

    static func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { crc, byte in
            (0..<8).reduce(crc ^ UInt32(byte)) { c, _ in c & 1 == 1 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        }
    }
}
