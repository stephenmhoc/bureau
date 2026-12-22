import ArgumentParser
import BureauCLIKit
import BureauClient
import BureauCore
import BureauKit
import Foundation

struct NoteCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "note", abstract: "List, read, write and edit notes.",
        subcommands: [NoteList.self, NoteShow.self, NoteNew.self, NoteEdit.self], defaultSubcommand: NoteList.self)
}

@MainActor
private func findNote(_ query: [String], _ session: Session, kinds: Set<NoteKind> = [.note, .handwritten], json: Bool) throws -> Note {
    let library = session.library, p = printer(session)
    switch Resolve.note(query, in: library.snapshot, kinds: kinds, search: { library.searchNotes($0) }) {
    case .one(let n): return n
    case .none: throw CLIError(.notFound, "No note matches.")
    case .many(let notes):
        if json {
            out(JSONOutput.string(Ambiguity(error: .init(code: "ambiguous", message: "That matches several notes."), candidates: notes.map { p.json($0) })))
        } else {
            out("That matches \(notes.count) notes:")
            out(notes.map { "  " + p.line($0) }.joined(separator: "\n"))
        }
        throw CLIError(.ambiguous, "That matches several notes; use an id or more words.", printedJSON: json)
    }
}

/// Prints a changed or new note as it is now.
@MainActor
private func show(_ id: UUID, _ session: Session, json: Bool) throws {
    guard let n = session.library.snapshot.note(id) else { throw CLIError.failure("The note couldn't be read back.") }
    let p = printer(session)
    out(json ? JSONOutput.string(p.json(n, body: true)) : p.line(n))
}

/// Everything on stdin, when it isn't a terminal.
private func pipedText() -> String? {
    isatty(STDIN_FILENO) == 1 ? nil : String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
}

struct NoteList: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(commandName: "list", abstract: "List notes, most recently edited first.")
    @OptionGroup var common: Common

    @Option(help: "Only the notes in this project or area (name or id).")
    var list: String?

    @Option(help: "Show at most this many.")
    var limit: Int = 50

    func validate() throws { if limit < 1 { throw ValidationError("--limit must be at least 1.") } }

    @MainActor func execute() async throws {
        let session = try await openAndSync(common), s = session.library.snapshot
        var place = ListID.notes
        if let list {
            switch Resolve.list(list, in: s, builtins: false) {
            case .success(let t): place = t.listID
            case .failure(.none): throw CLIError(.notFound, "No project or area matches --list.")
            case .failure(.ambiguous(let c)): try ambiguous(c, json: common.json)
            }
        }
        let notes = s.notes(in: place).prefix(limit), p = printer(session)
        if common.json { out(JSONOutput.string(notes.map { p.json($0) })) } else { out(notes.isEmpty ? "No notes." : notes.map(p.line).joined(separator: "\n")) }
    }
}

struct NoteShow: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(commandName: "show", abstract: "Print a note's text, by id, title, or words only it matches.")
    @OptionGroup var common: Common

    @Argument(help: "An id or short id, a title, or words to search for.")
    var note: [String]

    @MainActor func execute() async throws {
        let session = try await openAndSync(common), n = try findNote(note, session, json: common.json)
        if common.json { return out(JSONOutput.string(printer(session).json(n, body: true))) }
        if !n.title.isEmpty { out(n.title + "\n") }
        out(n.body)
    }
}

struct NoteNew: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "new", abstract: "Write a note. Its text comes from --body, or from stdin: `bureau note new \"Ideas\" < ideas.md`.")
    @OptionGroup var common: Common

    @Argument(help: "The title.")
    var title: [String]

    @Option(help: "The text, Markdown. Without it, what's piped in.")
    var body: String?

    @Option(help: "A project or area (name or id).")
    var list: String?

    @MainActor func execute() async throws {
        let text = body ?? pipedText() ?? ""
        let session = try await openAndSync(common), library = session.library
        var place = NotePlace()
        if let list {
            switch Resolve.list(list, in: library.snapshot, builtins: false) {
            case .success(let t): place = NotePlace(t.listID)
            case .failure(.none): throw CLIError(.notFound, "No project or area matches --list.")
            case .failure(.ambiguous(let c)): try ambiguous(c, json: common.json)
            }
        }
        guard let id = library.addNote(title.joined(separator: " "), body: text, in: place) else {
            throw CLIError.failure(library.lastError ?? "The note couldn't be added.")
        }
        await syncAfterWrite(session)
        try show(id, session, json: common.json)
    }
}

struct NoteEdit: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "edit", abstract: "Change a note's text or title. With no options, opens it in $EDITOR.",
        discussion: """
            --old and --new replace one piece of the text, which must be in the note exactly once. --stdin replaces the \
            whole text with what's piped in. Changes made elsewhere meanwhile are merged, and every version stays in \
            the note's history.
            """)
    @OptionGroup var common: Common

    @Argument(help: "An id or short id, a title, or words to search for.")
    var note: [String]

    @Option(help: "Text to replace, exactly as it is in the note.")
    var old: String?

    @Option(help: "What to put in its place.")
    var new: String?

    @Option(help: "Text to add at the end, on a line of its own.")
    var append: String?

    @Flag(help: "Replace the whole text with what's on stdin.")
    var stdin = false

    @Option(help: "A new title.")
    var title: String?

    func validate() throws {
        if (old == nil) != (new == nil) { throw ValidationError("--old and --new go together.") }
        if [old != nil, append != nil, stdin].count(where: { $0 }) > 1 { throw ValidationError("Use only one of --old with --new, --append and --stdin.") }
    }

    @MainActor func execute() async throws {
        let session = try await openAndSync(common), library = session.library
        let n = try findNote(note, session, json: common.json)
        var text = n.body
        if let old, let new {
            do { text = try TextEdit.apply([TextEdit(old: old, new: new)], to: n.body) } catch {
                throw CLIError.failure(error == .repeated(1) ? "--old is in the note more than once; include more of the text around it." : "--old isn't in the note exactly as given.")
            }
        } else if let append {
            text += (text.isEmpty || text.hasSuffix("\n") ? "" : "\n") + append + "\n"
        } else if stdin {
            guard let piped = pipedText() else { throw CLIError.usage("--stdin needs the text piped in.") }
            text = piped
        } else if title == nil {
            text = try Self.inEditor(n.body)
        }
        do {
            // Against the text as it was read, in case a sync brought another change meanwhile.
            if text != n.body { try library.store.editNote(n.ref, body: text, seen: n.body) }
        } catch { throw CLIError.failure("The note couldn't be saved here.") }
        if let title, title != n.title { library.set(n.ref, ["title": .string(title)]) }
        if let error = library.lastError { throw CLIError.failure(error) }
        library.reload()
        await syncAfterWrite(session)
        try show(n.id, session, json: common.json)
    }

    /// The text as saved in the person's editor, by way of a file only they can read, which is deleted after.
    private static func inEditor(_ text: String) throws -> String {
        guard isatty(STDIN_FILENO) == 1 else { throw CLIError.usage("Say what to change with --old and --new, --append, --stdin or --title.") }
        let env = ProcessInfo.processInfo.environment
        let editor = [env["VISUAL"], env["EDITOR"]].compactMap { $0 }.first { !$0.isEmpty } ?? "vi"
        let dir = FileManager.default.temporaryDirectory.appending(path: "bureau-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "note.md")
        try Data(text.utf8).write(to: file)
        let p = Process()
        p.executableURL = URL(filePath: "/bin/sh")
        // $EDITOR may carry options, as in "code --wait".
        p.arguments = ["-c", editor + " \"$1\"", "sh", file.path]
        try p.run()
        // An editor needs the terminal, which only the foreground process group may read.
        let own = getpgrp()
        signal(SIGTTOU, SIG_IGN)
        tcsetpgrp(STDIN_FILENO, getpgid(p.processIdentifier))
        p.waitUntilExit()
        tcsetpgrp(STDIN_FILENO, own)
        guard p.terminationStatus == 0 else { throw CLIError.failure("The editor didn't finish; the note wasn't changed.") }
        return String(decoding: try Data(contentsOf: file), as: UTF8.self)
    }
}

struct JournalCommand: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(commandName: "journal", abstract: "Read agents' journal: the latest entry, or one by id. --list lists them.")
    @OptionGroup var common: Common

    @Argument(help: "An entry's id or short id, or its title.")
    var entry: [String] = []

    @Flag(help: "List entries, newest first.")
    var list = false

    @Option(help: "List at most this many.")
    var limit: Int = 20

    func validate() throws { if limit < 1 { throw ValidationError("--limit must be at least 1.") } }

    @MainActor func execute() async throws {
        let session = try await openAndSync(common), p = printer(session)
        let entries = session.library.snapshot.notes(in: .journal)
        if list {
            let shown = entries.prefix(limit)
            return out(common.json ? JSONOutput.string(shown.map { p.json($0) }) : shown.isEmpty ? "The journal is empty." : shown.map(p.line).joined(separator: "\n"))
        }
        let n: Note
        if entry.isEmpty {
            guard let latest = entries.first else { throw CLIError(.notFound, "The journal is empty.") }
            n = latest
        } else { n = try findNote(entry, session, kinds: [.journal], json: common.json) }
        out(common.json ? JSONOutput.string(p.json(n, body: true)) : p.line(n) + "\n\n" + n.body)
    }
}

// MARK: MCP

struct MCPCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "mcp", abstract: "Serve Bureau's tools to an agent over MCP: `claude mcp add bureau -- bureau mcp`.",
        subcommands: [MCPServe.self, MCPKey.self], defaultSubcommand: MCPServe.self)
}

struct MCPServe: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "serve", abstract: "Serve on stdin and stdout until stdin closes. What `bureau mcp` does.",
        discussion: """
            Acts as the agent whose key it finds in BUREAU_KEY, or saved with `bureau mcp key`, and offers only the tools \
            that key allows. BUREAU_SERVER and BUREAU_SERVER_KEY say which server; without them it's the one this \
            Mac's CLI is connected to.
            """)
    @OptionGroup var common: Common

    @MainActor func execute() async throws {
        let env = common.environment
        let session = AgentLink.newSession()
        let link = try AgentLink(transport: Self.client(try AgentKey.load(env), session: session), session: session)
        // Writing to a client that's gone ends the process quietly.
        signal(SIGPIPE, SIG_DFL)
        await MCPServer(host: AgentTools(link)).serve(MCPServer.standardInput()) { line in
            FileHandle.standardOutput.write(Data((line + "\n").utf8))
        }
    }

    static func client(_ c: Connection, session: String) throws -> SealedClient {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        guard let key = try? c.pinnedKeyConfig() else { throw CLIError.failure("The saved server key isn't valid.") }
        return SealedClient(baseURL: c.serverURL, keyConfig: key, token: c.token, agentSession: session, session: URLSession(configuration: config))
    }
}

struct MCPKey: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "key", abstract: "Save an agent's key in the Keychain for `bureau mcp`, after checking it with the server.",
        discussion: "Paste the key at the prompt (it isn't shown), or pipe it in. It's never taken as an argument, which would keep it in your shell history.")
    @OptionGroup var common: Common

    @Flag(help: "Forget the saved key instead.")
    var remove = false

    @MainActor func execute() async throws {
        let env = common.environment
        if remove {
            do { try env.agentKeychain.delete() } catch { throw CLIError.failure("Couldn't remove the key from the Keychain (\(error)).") }
            return out(common.json ? JSONOutput.string(["saved": false]) : "Forgotten.")
        }
        let key = try SetupLinkInput.read(prompt: "Agent key (not shown as you paste): ", missing: "No key was given.")
        var c = try AgentKey.connection(key: key, env)
        let me: AgentSelf
        do { me = try await MCPServe.client(c, session: AgentLink.newSession()).agentSelf() } catch SealedClient.Failure.server(401, _) {
            throw CLIError(.notConnected, "The server doesn't know that key. Nothing was saved.")
        } catch { throw CLIError.failure("Couldn't check the key with the server. Nothing was saved.") }
        c.deviceName = me.name
        do { try env.agentKeychain.save(c) } catch { throw CLIError.failure("Couldn't save the key in the Keychain (\(error)).") }
        if common.json { out(JSONOutput.string(["agent": me.name])) } else {
            out("Saved the key of \(me.name). Add it to Claude Code with: claude mcp add bureau -- bureau mcp")
        }
    }
}
