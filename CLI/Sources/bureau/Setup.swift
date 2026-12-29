#if canImport(CryptoKit)
import ArgumentParser
import BureauAgent
import BureauCLIKit
import BureauClient
import BureauCore
import BureauKit
import Foundation

/// This copy of the CLI, where it really is: inside Bureau.app it only works in place.
let thisTool = (Bundle.main.executableURL ?? URL(filePath: CommandLine.arguments[0])).resolvingSymlinksInPath().path

private func skillFiles(_ agent: String) -> SkillFiles { SkillFiles(folder: ClaudeCode().skills, tool: thisTool, agent: agent) }

/// Brings this agent's installed skills up to this version, and says whether it has them all.
@discardableResult
func refreshSkills(_ c: Connection) -> Bool {
    let home = ClaudeCode().home
    let files = skillFiles(c.deviceName)
    // The folders other agents on a Mac look in, for skills installed there with `bureau skills install --folder`.
    for folder in [files.folder] + [".agents/skills", ".codex/skills", ".cursor/skills", ".gemini/skills"].map({ home.appending(path: $0) }) {
        SkillFiles(folder: folder, tool: files.tool, agent: files.agent).refresh()
    }
    return files.hasAll
}

/// What became of each skill, in words.
private func report(_ found: [(id: String, state: SkillFiles.State)]) -> [String] {
    var lines: [String] = []
    func say(_ states: Set<SkillFiles.State>, _ words: String) {
        let ids = found.filter { states.contains($0.state) }.map(\.id)
        if !ids.isEmpty { lines.append("\(words): \(ids.joined(separator: ", ")).") }
    }
    say([.missing, .outdated], "Installed")
    say([.current], "Up to date already")
    say([.edited], "Left alone, as you changed them")
    say([.failed], "Couldn't be written to that folder")
    say([.foreign], "Left alone, as something that isn't Bureau's has that name")
    return lines
}

struct Setup: ParsableCommand, Runnable {
    enum Kind: String, ExpressibleByArgument, CaseIterable { case claudeCode = "claude-code", other }

    static let configuration = CommandConfiguration(
        abstract: "Connect an agent on this Mac: claude-code, or other for Codex, Cursor, Gemini CLI and the rest.",
        discussion: """
            Copy the agent's key in Bureau's Settings › Agents and paste it at the prompt (it isn't shown). It's checked \
            with your server and kept in your Keychain, never in the agent's own settings. Run it again to repair it or to \
            give the agent a new key; just press Return to keep the key it has.
            """)
    @OptionGroup var common: Common

    @Argument(help: "claude-code or other.")
    var kind: Kind?

    @Option(help: "Forget this agent: its key here, and what was set up for it in Claude Code.")
    var remove: String?

    func validate() throws {
        if (kind == nil) == (remove == nil) { throw ValidationError("Say which: `bureau setup claude-code`, `bureau setup other`, or `bureau setup --remove <agent>`.") }
    }

    @MainActor func execute() async throws {
        try requireOwner(common)
        let saved = SavedAgents(common.environment)
        if let remove { return try forget(remove, saved) }
        guard let kind else { return }

        let me = try await save(kind, saved)
        if !common.json { out("The key of \(me) works and is in your Keychain.") }
        switch kind {
        case .claudeCode: try claudeCode(me)
        case .other: other(me)
        }
    }

    /// Checks the key with the server and keeps it. The agent's name, which the server says.
    @MainActor private func save(_ kind: Kind, _ saved: SavedAgents) async throws -> String {
        var name = AgentSkill.agent
        if case .ours(let agent?) = ClaudeCode().current() { name = agent }
        let had = kind == .claudeCode ? (try? saved.load(name)) : nil
        var c: Connection
        do {
            let text = try SetupLinkInput.read(prompt: had == nil ? "Paste the agent's key (it isn't shown): " : "Paste the agent's key (it isn't shown), or press Return to keep the one it has: ", missing: "")
            do { c = try AgentSetupLink.parse(text) } catch {
                throw CLIError.usage("That isn't an agent's key. Copy it again in Bureau's Settings › Agents, then run this again. Nothing was saved.")
            }
        } catch let e as CLIError where e.message.isEmpty {
            guard let had else { throw CLIError.usage("No key was given. Copy it in Bureau's Settings › Agents, then run this again.") }
            c = had
        }
        // A link from somewhere else would have the agent take someone else's word for mine.
        if let mine = try? common.environment.keychain.load(), mine.keyConfig != c.keyConfig {
            throw CLIError.failure("That key is for another server than the one this Mac is connected to. Copy it again in Bureau's Settings › Agents, then run this again. Nothing was saved.")
        }
        do { c.deviceName = try await MCPServe.client(c, session: AgentLink.newSession()).agentSelf().name } catch SealedClient.Failure.server(401, _) {
            throw CLIError(.notConnected, "Your server doesn't know that key: it was replaced, or has expired. Make a new one in Bureau's Settings › Agents, then run this again. Nothing was changed.")
        } catch SealedClient.Failure.server(423, _) {
            throw CLIError(.notConnected, "That agent is paused. Turn it back on in Bureau's Settings › Agents, then run this again. Nothing was changed.")
        } catch {
            throw CLIError.failure("Can't reach your server at \(c.serverURL.host() ?? "its address"). Check that this Mac is online and that Tailscale is connected if you use it, then run this again. Nothing was changed.")
        }
        if had?.token != c.token || had?.deviceName != c.deviceName { try saved.save(c) }
        return c.deviceName
    }

    private func server(_ agent: String) -> [String] {
        let env = common.environment
        return [thisTool, "mcp", "--agent", agent] + (env.keychainService == CLIEnvironment.defaultKeychainService ? [] : ["--keychain-service", env.keychainService])
    }

    private func claudeCode(_ agent: String) throws {
        let code = ClaudeCode(), byHand = ClaudeCode.quoted(["claude"] + ClaudeCode.addArguments(server(agent)))
        let files = skillFiles(agent)
        var lines: [String] = [], isAdded = false
        // First, so that either way of working is there even if the other can't be set up.
        let skills = AgentSkill.all.map { s in (id: s.id, state: (try? files.install(s)) ?? .failed) }
        if case .other = code.current() {
            lines.append("Claude Code already has a server called \(ClaudeCode.entry) that isn't this one, so it was left alone. To use this one, remove that with `claude mcp remove bureau --scope user` and run this again.")
        } else if let claude = code.command() {
            do {
                try code.add(server(agent), with: claude)
                isAdded = true
                lines.append("Added Bureau to Claude Code, for every project.")
            } catch { lines.append("Claude Code didn't take it. Run this yourself:\n\n  \(byHand)\n") }
        } else {
            lines.append("Claude Code's command wasn't found. If it's installed, run this where `claude` works:\n\n  \(byHand)\n")
        }
        let installed = report(skills)
        if common.json {
            out(JSONOutput.string(Value.object(["agent": .string(agent), "claude_code": .bool(isAdded), "command": .string(byHand),
                                                "skills": .object(Dictionary(uniqueKeysWithValues: skills.map { ($0.id, .string($0.state.rawValue)) }))])))
        } else {
            out((lines + installed.enumerated().map { $0.offset == 0 ? "Skills: " + $0.element.prefix(1).lowercased() + $0.element.dropFirst() : $0.element }).joined(separator: "\n"))
            if isAdded {
                out("""

                    Done. Start a new Claude Code conversation and ask: What's on my plate?
                    Claude Code asks before it first uses each tool. To allow them all, type /permissions there and allow mcp__bureau__*.
                    """)
            }
        }
        if !isAdded { throw CLIError(.failure, "Claude Code isn't connected yet.", printedJSON: common.json) }
    }

    private func other(_ agent: String) {
        let words = server(agent), quoted = words.map { "\"" + $0.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let args = quoted.dropFirst().joined(separator: ", "), run = ClaudeCode.quoted([thisTool])
        let json = "{\"mcpServers\": {\"bureau\": {\"type\": \"stdio\", \"command\": \(quoted[0]), \"args\": [\(args)]}}}"
        if common.json { return out(JSONOutput.string(Value.object(["agent": .string(agent), "command": .array(words.map(Value.string))]))) }
        out("""

            There are two ways, and either is enough.

            1. As tools (MCP)

            Codex: run
              \(ClaudeCode.quoted(["codex", "mcp", "add", "bureau", "--"] + words))

            Gemini CLI: run
              \(ClaudeCode.quoted(["gemini", "mcp", "add", "-s", "user", "bureau", words[0], "--"] + words.dropFirst()))

            Cursor: put this in ~/.cursor/mcp.json, or add the "bureau" part to the servers there
              \(json)

            Anything else that takes MCP servers: the command is
              \(ClaudeCode.quoted(words))

            2. As commands

            Tell the agent, in its own instructions (AGENTS.md, GEMINI.md or its rules):
              My to-dos and notes are in Bureau. Before you use them, run: \(run) tool skill '{"name": "bureau"}' --agent \(agent)

            If it reads skills from a folder, this puts them there:
              \(run) skills install --agent \(agent) --folder <folder>
            """)
    }

    private func forget(_ agent: String, _ saved: SavedAgents) throws {
        let had = try saved.remove(agent), code = ClaudeCode(), files = skillFiles(agent)
        var lines = [had ? "Forgot the key of \(agent)." : "No key was saved for \(agent)."], failed = false
        if case .ours(agent) = code.current() {
            do {
                guard let claude = code.command() else { throw CLIError.failure("") }
                try code.remove(with: claude)
                lines.append("Removed Bureau from Claude Code.")
            } catch {
                failed = true
                lines.append("To take it out of Claude Code, run: claude mcp remove bureau --scope user")
            }
        }
        do {
            let states = AgentSkill.all.map { ($0.id, (try? files.remove($0.id)) ?? .failed) }
            if states.contains(where: { $0.1 == .current }) { lines.append("Removed its skills.") }
            let kept = states.filter { $0.1 == .edited }.map(\.0)
            if !kept.isEmpty { lines.append("Left alone, as you changed them: \(kept.joined(separator: ", ")).") }
        }
        if had { lines.append("The key still works anywhere else it's kept. To end that, delete the agent in Bureau's Settings › Agents.") }
        if common.json { out(JSONOutput.string(Value.object(["agent": .string(agent), "removed": .bool(had)]))) } else { out(lines.joined(separator: "\n")) }
        if !had || failed { throw CLIError(.failure, had ? "Claude Code still has it." : "There was nothing saved under that name.", printedJSON: common.json) }
    }
}

struct SkillsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(commandName: "skills", abstract: "Bureau's skills, which teach an agent to use it well.",
                                                    subcommands: [List.self, Install.self, Remove.self], defaultSubcommand: List.self)

    struct Place: ParsableArguments {
        @Option(help: "The folder the agent reads skills from. Claude Code's unless given.")
        var folder: String?

        @Argument(help: "Only these. All of them unless given.")
        var ids: [String] = []

        func files(_ common: Common) throws -> SkillFiles {
            let names = SavedAgents(common.environment).names()
            if common.agent == nil, folder != nil, names.count > 1 { throw CLIError.usage("Say which agent they're for with --agent: \(names.joined(separator: ", ")).") }
            var usual = names.count == 1 ? names[0] : AgentSkill.agent
            if folder == nil, case .ours(let agent?) = ClaudeCode().current() { usual = agent }
            let agent = common.agent ?? usual
            return SkillFiles(folder: folder.map { URL(filePath: ($0 as NSString).expandingTildeInPath, directoryHint: .isDirectory) } ?? ClaudeCode().skills, tool: thisTool, agent: agent)
        }

        func skills() throws -> [AgentSkill] {
            if let wrong = ids.first(where: { id in !AgentSkill.all.contains { $0.id == id } }) { throw CLIError(.notFound, "There's no skill called \(wrong). `bureau skills list` shows them.") }
            return ids.isEmpty ? AgentSkill.all : AgentSkill.all.filter { ids.contains($0.id) }
        }
    }

    struct List: ParsableCommand, Runnable {
        static let configuration = CommandConfiguration(abstract: "Show the skills there are, and which are installed.")
        @OptionGroup var common: Common
        @OptionGroup var place: Place

        @MainActor func execute() async throws {
            let files = try place.files(common), skills = try place.skills()
            if common.json { return out(JSONOutput.string(Value.array(skills.map { .object(["id": .string($0.id), "title": .string($0.title), "summary": .string($0.summary), "state": .string(files.state($0).rawValue)]) }))) }
            for s in skills {
                let state = switch files.state(s) {
                case .missing: "not installed"
                case .current: "installed"
                case .outdated: "installed, an older version or for another agent"
                case .edited: "installed, changed by you"
                case .foreign, .failed: "something else has its name"
                }
                out("\(s.id) (\(state))\n  \(s.summary)")
            }
        }
    }

    struct Install: ParsableCommand, Runnable {
        static let configuration = CommandConfiguration(abstract: "Install them, or bring them up to date. What you changed is left alone.")
        @OptionGroup var common: Common
        @OptionGroup var place: Place

        @MainActor func execute() async throws { try each(common, place) { try $0.install($1) } say: { report($0) } }
    }

    struct Remove: ParsableCommand, Runnable {
        static let configuration = CommandConfiguration(abstract: "Remove them. What you changed is left alone.")
        @OptionGroup var common: Common
        @OptionGroup var place: Place

        @MainActor func execute() async throws {
            try each(common, place) { try $0.remove($1.id) } say: { found in
                let removed = found.filter { $0.state == .current }.map(\.id)
                return (removed.isEmpty ? ["None were removed."] : ["Removed: \(removed.joined(separator: ", "))."]) + report(found.filter { $0.state == .edited || $0.state == .foreign })
            }
        }
    }

    private static func each(_ common: Common, _ place: Place, _ act: (SkillFiles, AgentSkill) throws -> SkillFiles.State, say: ([(id: String, state: SkillFiles.State)]) -> [String]) throws {
        let files = try place.files(common)
        let found: [(id: String, state: SkillFiles.State)]
        do { found = try place.skills().map { ($0.id, try act(files, $0)) } } catch let e as CLIError { throw e } catch { throw CLIError.failure("That folder can't be written to.") }
        if common.json { out(JSONOutput.string(Value.object(Dictionary(uniqueKeysWithValues: found.map { ($0.id, .string($0.state.rawValue)) })))) } else { out(say(found).joined(separator: "\n")) }
    }
}
#endif
