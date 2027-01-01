import ArgumentParser
import BureauCLIKit
import BureauCore
import BureauKit
import Foundation

/// Exit codes: 0 ok, 1 error, 2 usage, 3 not connected.
@main
enum Main {
    @MainActor
    static func main() async {
        let args = Array(CommandLine.arguments.dropFirst())
        let json = args.contains("--json")
        do {
            let command = try Bureau.parseAsRoot(args)
            guard let runnable = command as? any Runnable else {
                // Help: its run() throws the help text as a clean exit.
                var other = command
                try other.run()
                return
            }
            try await runnable.execute()
        } catch let error as CLIError {
            report(error, json: json)
            exit(error.exitCode)
        } catch {
            if let refused = error as? ToolFailure {
                // It may name lists, so it goes where content goes.
                if !json { print("error: \(refused.message)") }
                report(CLIError(.failure, json ? "That didn't work." : "That didn't work; the reason is in the output.", printedJSON: true), json: json)
                if json { print(JSONOutput.string(["error": ["code": CLIError.Code.failure.rawValue, "message": refused.message]])) }
                exit(1)
            }
            let code = Bureau.exitCode(for: error)
            if code == .success { Bureau.exit(withError: error) }   // help and --version
            if code == .validationFailure {
                FileHandle.standardError.write(Data((Bureau.fullMessage(for: error) + "\n").utf8))
                exit(2)
            }
            report(CLIError.failure("\(error)"), json: json)
            exit(1)
        }
    }

    static func report(_ error: CLIError, json: Bool) {
        FileHandle.standardError.write(Data("bureau: \(error.message)\n".utf8))
        if json, !error.printedJSON {
            print(JSONOutput.string(["error": ["code": error.code.rawValue, "message": error.message]]))
        }
    }
}

/// A command the CLI runs. Each implementation runs on the main actor, where the library lives.
protocol Runnable {
    @MainActor func execute() async throws
}

/// Commands that only make sense as me. None of them are in the Linux build, which only ever acts as an agent.
#if canImport(Security)
private let ownerCommands: [any ParsableCommand.Type] = [Setup.self, NightlyCommand.self, TrashCommand.self, Connect.self, Disconnect.self]
#else
private let ownerCommands: [any ParsableCommand.Type] = []
#endif

struct Bureau: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "bureau",
        abstract: "Bureau's to-dos and notes from the command line.",
        discussion: """
            Each command syncs with the server first (if it can't, it warns and uses the local copy; changes go next \
            time). Ids are shown short, as their last 8 hex digits; the full id, or any unique tail of 4 or more of its \
            digits, works anywhere an id does. An agent acts under its own name, never as the owner: it's told from what runs \
            the command, or named with --agent. Put a # before a short tail that's also a word or a number ('#feed'). Exit codes: 0 ok, 1 error, 2 usage, 3 not connected.
            """,
        subcommands: [Today.self, ListCommand.self, Add.self, Done.self, Find.self, NoteCommand.self, JournalCommand.self, Status.self] + ownerCommands,
        groupedSubcommands: [CommandGroup(name: "For agents:", subcommands: agentCommands)],
        defaultSubcommand: Today.self
    )
}

/// Options every command takes.
struct Common: ParsableArguments {
    @Flag(help: "Print stable JSON (with ids) instead of text.")
    var json = false

    @Option(help: "Act as this agent, whose key was saved with `bureau setup`.")
    var agent: String?

    @Option(help: .hidden)
    var keychainService: String?

    var environment: CLIEnvironment { CLIEnvironment(keychainService: keychainService) }
}

// MARK: Output

func out(_ text: String) { print(text) }

func warn(_ text: String) { FileHandle.standardError.write(Data("bureau: \(text)\n".utf8)) }

/// What a command reads from: my replica, or what an agent's key may see.
@MainActor
protocol Opened {
    var library: Library { get }
}
extension AgentLink: Opened {}

#if canImport(CryptoKit)
let toolPath: String? = thisTool
#else
let toolPath: String? = nil
#endif

/// The agent this command must act as, with what it can see up to date; nil when it acts as me.
@MainActor
func openAgent(_ common: Common, refreshes: Bool = true) async throws -> AgentTools? {
    guard case .agent(let connection) = try Acting.now(common.environment, agent: common.agent) else { return nil }
    let session = AgentLink.commandSession()
    let link = try AgentLink(transport: try MCPServe.client(connection, session: session), session: session)
    warn("acting as the agent \(try await link.identify().name).")
    if refreshes { try await link.refresh() }   // a tool does it itself
    #if canImport(CryptoKit)
    refreshSkills(connection)
    #endif
    return AgentTools(link, tool: toolPath)
}

/// For commands that only read.
@MainActor
func openToRead(_ common: Common, needs: Permission.Kind) async throws -> any Opened {
    if let agent = try await openAgent(common) {
        // An empty list would look like nothing's there.
        guard agent.link.me?.policy.mayAny(.read, needs) == true else { throw CLIError.failure("The owner doesn't let this agent read those.") }
        return agent.link
    }
    return try await openAsOwner(common)
}

/// Prints what an agent's change made.
func printResult(_ value: Value, json: Bool) {
    guard case .object(let f) = value else { return }
    if json {
        out(JSONOutput.string(value))
        if f["done"] == false { exit(1) }
        return
    }
    if let id = f["id"]?.string { out(UUID(uuidString: id).map(ShortID.of) ?? id) }
    if let title = f["title"]?.string { out("  " + title) }
    if let message = f["message"]?.string { out("  " + message) }
    if let left = f["left_today"]?.int { out("  \(left) more today.") }
    if f["done"] == false { exit(1) }
}

#if canImport(Security)
extension Session: Opened {}

/// Refuses when this must act as an agent: these commands change what I alone may.
func requireOwner(_ common: Common) throws {
    let environment = ProcessInfo.processInfo.environment
    guard common.agent == nil, environment["BUREAU_KEY"] == nil, !Acting.runsUnderAnAgent(environment) else {
        throw CLIError.failure("Only the owner can do that, and this is running as an agent. They can run it themselves in Terminal.")
    }
}

/// Opens my replica and syncs, warning on stderr when that fails. Never for an agent, whichever command asks.
@MainActor
func openAsOwner(_ common: Common) async throws -> Session {
    try requireOwner(common)
    let session = try Session.open(common.environment)
    let outcome = await session.sync()
    if case .unauthorized = outcome {
        warn("\(outcome.warning!) Showing the local copy.")
    } else if let w = outcome.warning {
        warn("\(w); showing the local copy.")
    }
    return session
}

/// Syncs after a change, saying where it is if it didn't go.
@MainActor
func syncAfterWrite(_ session: Session) async {
    let outcome = await session.sync()
    if let w = outcome.warning { warn("\(w); the change is saved here and will sync next time.") }
}
#else
@MainActor
func openAsOwner(_ common: Common) async throws -> any Opened { throw CLIError.notConnected }
#endif

@MainActor
func printer(_ session: any Opened) -> Printer {
    Printer(snapshot: session.library.snapshot, today: session.library.today, calendar: session.library.calendar)
}

/// Prints list candidates to stdout and throws, for a name that matches several projects or areas.
func ambiguous(_ candidates: [Candidate], json: Bool) throws -> Never {
    if json {
        out(JSONOutput.string(Ambiguity(error: .init(code: "ambiguous", message: "That name matches several lists."), candidates: candidates)))
    } else {
        out("That matches several lists:")
        for c in candidates { out("  \(c.shortId)  \(c.title)  (\(c.kind))") }
    }
    throw CLIError(.ambiguous, "That name matches several lists; use more of the name or an id.", printedJSON: json)
}

struct Ambiguity<C: Encodable>: Encodable {
    struct E: Encodable { var code: String; var message: String }
    var error: E
    var candidates: [C]
}

// MARK: Commands

struct Today: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(abstract: "Show Today, This Evening, and agents' suggestions waiting.")
    @OptionGroup var common: Common

    @MainActor func execute() async throws {
        let session = try await openToRead(common, needs: .todos)
        let p = printer(session)
        let r = p.render(.builtin(.today), session.library.list(.today))
        out(common.json ? JSONOutput.string(r.json) : r.text)
    }
}

struct ListCommand: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "list",
        abstract: "Show a list: inbox, today, upcoming, anytime, logbook, deadlines, repeating, or a project or area by name or id.")
    @OptionGroup var common: Common

    @Argument(help: "The list. Project and area names match case-insensitively, or by a unique prefix.")
    var name: [String] = ["inbox"]

    @Option(help: "Show at most this many to-dos (the Logbook shows 50 unless given).")
    var limit: Int?

    func validate() throws {
        if let limit, limit < 1 { throw ValidationError("--limit must be at least 1.") }
    }

    @MainActor func execute() async throws {
        let session = try await openToRead(common, needs: .todos)
        let s = session.library.snapshot
        let target: ListTarget
        switch Resolve.list(name.joined(separator: " "), in: s) {
        case .success(let t): target = t
        case .failure(.none): throw CLIError(.notFound, "No list, project or area matches that name.")
        case .failure(.ambiguous(let c)): try ambiguous(c, json: common.json)
        }
        let limit = limit ?? (target == .builtin(.logbook) ? 50 : nil)
        let r = printer(session).render(target, session.library.list(target.listID), limit: limit)
        out(common.json ? JSONOutput.string(r.json) : r.text)
    }
}

struct Add: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        abstract: "Add a to-do. The text reads like Quick Entry: \"Call the bank tomorrow 9am #Personal @errand !fri\".",
        discussion: """
            #Name puts it in a project or area, @tag tags it, !day or "due day" sets a deadline, and a date at the end \
            sets When. Flags override what the text says. Prints the new to-do's id.
            """)
    @OptionGroup var common: Common

    @Argument(help: "The to-do, with optional #list, @tags, !deadline and a trailing date.")
    var text: [String]

    @Option(help: "Notes.")
    var notes: String?

    @Option(help: "A project or area (name or id), or inbox.")
    var list: String?

    @Option(help: "When: today, tonight, tomorrow 9am, fri, 2027-01-05, or anytime for no date.")
    var when: String?

    @Option(help: "Deadline: fri, dec 24, 2027-01-05, or none.")
    var deadline: String?

    @Option(name: .customLong("tag"), help: "A tag; repeat for more.")
    var tags: [String] = []

    @Option(name: .customLong("repeat"), help: "How it comes round: every weekday, every 2 weeks on mon, monthly on the last day, 3 days after completion, weekly 5 times.")
    var repeats: String?

    @Option(help: "How much it matters: high, medium or low.")
    var priority: String?

    @MainActor func execute() async throws {
        let request = AddRequest(text: text.joined(separator: " "), notes: notes, list: list, when: when, deadline: deadline, tags: tags, repeats: repeats, priority: priority)
        func plan(_ library: Library) throws -> AddPlan {
            do {
                return try AddPlanner.plan(request, snapshot: library.snapshot, tags: library.allTags, today: library.today, calendar: library.calendar)
            } catch let a as AmbiguousList { try ambiguous(a.candidates, json: common.json) }
        }
        if let agent = try await openAgent(common) {
            return printResult(try await agent.add(try plan(agent.link.library)), json: common.json)
        }
        #if canImport(Security)
        let session = try await openAsOwner(common)
        let library = session.library
        let plan = try plan(library)
        guard let id = library.addTodo(plan.title, at: plan.placement, fields: plan.fields) else {
            throw CLIError.failure(library.lastError ?? "The to-do couldn't be added.")
        }
        await syncAfterWrite(session)
        let p = printer(session)
        if common.json {
            guard let t = library.snapshot.todo(id) else { throw CLIError.failure("The new to-do couldn't be read back.") }
            out(JSONOutput.string(p.json(t)))
        } else {
            out(ShortID.of(id))
            if let t = library.snapshot.todo(id) { out("  " + p.line(t)) }
        }
        #endif
    }
}

struct Done: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        abstract: "Complete a to-do, by id, short id, or search words that match exactly one open to-do.",
        discussion: "An agent can hand over what it made as a note: `bureau done <id> --note \"Findings\" < findings.md`.")
    @OptionGroup var common: Common

    @Argument(help: "An id or short id, or words to search for.")
    var query: [String]

    @Option(help: "For agents: the title of a note to hand over with it. Its text, Markdown, is piped in.")
    var note: String?

    func validate() throws {
        if query.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { throw ValidationError("Say which to-do.") }
    }

    @MainActor func execute() async throws {
        if let agent = try await openAgent(common) {
            guard case .one(let t) = Resolve.todo(query, in: agent.link.library.snapshot, search: { agent.link.library.search($0) }) else {
                throw CLIError(.notFound, "Not exactly one to-do matches; use an id.")
            }
            var fields: Fields = ["id": .ref(t.id)]
            if let note { fields["note"] = .object(["title": .string(note), "body": .string(pipedText() ?? "")]) }
            return printResult(try await agent.call("finish_todo", fields), json: common.json)
        }
        if note != nil { throw CLIError.usage("--note is for agents.") }
        #if canImport(Security)
        let session = try await openAsOwner(common)
        let library = session.library
        let p = printer(session)
        switch Resolve.todo(query, in: library.snapshot, search: { library.search($0) }) {
        case .none:
            throw CLIError(.notFound, "No open to-do matches.")
        case .many(let todos):
            if common.json {
                out(JSONOutput.string(Ambiguity(error: .init(code: "ambiguous", message: "That matches several to-dos."),
                                                candidates: todos.map(p.json))))
            } else {
                out("That matches \(todos.count) to-dos; nothing was changed:")
                out(todos.map { "  " + p.line($0) }.joined(separator: "\n"))
            }
            throw CLIError(.ambiguous, "That matches several to-dos; use an id or more words.", printedJSON: common.json)
        case .one(let t):
            if t.isDone {
                if common.json { out(JSONOutput.string(p.json(t))) } else { out("Already done: " + p.line(t)) }
                return
            }
            library.complete(t.id)
            guard library.snapshot.todo(t.id)?.isDone == true else {
                throw CLIError.failure(library.lastError ?? "The to-do couldn't be completed.")
            }
            await syncAfterWrite(session)
            let done = library.snapshot.todo(t.id) ?? t
            if common.json { out(JSONOutput.string(printer(session).json(done))) } else { out(printer(session).line(done)) }
        }
        #endif
    }
}

struct Find: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(abstract: "Search to-dos: every word as a prefix, open ones first. For an agent, notes too, with the line that matched.")
    @OptionGroup var common: Common

    @Argument(help: "Words to search for.")
    var words: [String]

    @Option(help: "Show at most this many.")
    var limit: Int = 50

    @Option(help: "For agents: only todos, notes, handwritten or journal.")
    var type: String?

    @Option(help: "For agents: only in this project or area.")
    var list: String?

    func validate() throws {
        if limit < 1 { throw ValidationError("--limit must be at least 1.") }
        if words.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { throw ValidationError("Say what to find.") }
    }

    @MainActor func execute() async throws {
        if let agent = try await openAgent(common, refreshes: false) {
            var fields: Fields = ["query": .string(words.joined(separator: " ")), "limit": .int(Int64(limit))]
            (fields["type"], fields["list"]) = (type.map(Value.string), list.map(Value.string))
            return printAnswer(try await agent.call("find", fields), json: common.json)
        }
        if type != nil || list != nil { throw CLIError.usage("--type and --list are for agents.") }
        let session = try await openToRead(common, needs: .todos)
        let found = Array(session.library.search(words.joined(separator: " "), limit: .max)
            .filter { $0.state != .dismissed }.prefix(limit))
        let p = printer(session)
        if common.json {
            out(JSONOutput.string(found.map(p.json)))
        } else if found.isEmpty {
            out("Nothing found.")
        } else {
            out(p.lines(found))
        }
    }
}

struct StatusJSON: Encodable {
    var connected: Bool
    var server: String?
    var device: String?
    var sync: String?
    var lastSync: String?
    var unsent: Int?
    var refused: Int?
    var database: String?

    enum CodingKeys: String, CodingKey { case connected, server, device, sync, lastSync, unsent, refused, database }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(connected, forKey: .connected)
        try c.encode(server, forKey: .server)
        try c.encode(device, forKey: .device)
        try c.encode(sync, forKey: .sync)
        try c.encode(lastSync, forKey: .lastSync)
        try c.encode(unsent, forKey: .unsent)
        try c.encode(refused, forKey: .refused)
        try c.encode(database, forKey: .database)
    }
}

struct Status: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(abstract: "Show the server, this device's name, the last sync and unsent changes.")
    @OptionGroup var common: Common

    @MainActor func execute() async throws {
        if case .agent(let c) = try Acting.now(common.environment, agent: common.agent) {
            let me = try await AgentLink(transport: try MCPServe.client(c, session: AgentLink.commandSession()), session: "status").identify()
            if common.json { return out(JSONOutput.string(me)) }
            out("Server:    \(c.serverURL.host() ?? c.serverURL.absoluteString)")
            out("Agent:     \(me.name)")
            out("May:       \(me.permissions.map(\.rawValue).sorted().joined(separator: ", "))")
            if let l = me.limits, let t = me.today { out("Today:     \(t.suggestions) of \(l.suggestions) new to-dos, \(t.needsYou) of \(l.needsYou) Needs you flags, \(t.notes) of \(l.notes) new notes") }
            return
        }
        #if canImport(Security)
        let session: Session
        do { session = try Session.open(common.environment) } catch let e as CLIError where e.code == .notConnected {
            if common.json { out(JSONOutput.string(StatusJSON(connected: false))) } else { out("Not connected.") }
            throw CLIError(e.code, e.message, printedJSON: common.json)
        }
        let outcome = await session.sync()
        let c = session.connection
        let last = session.lastSynced
        if common.json {
            out(JSONOutput.string(StatusJSON(connected: true, server: c.serverURL.absoluteString, device: c.deviceName, sync: outcome.name,
                                             lastSync: last.map { ISO8601DateFormatter().string(from: $0) }, unsent: session.unsent,
                                             refused: session.refused, database: session.environment.replicaURL(c).path)))
        } else {
            out("Server:    \(c.serverURL.host() ?? c.serverURL.absoluteString)")
            out("Device:    \(c.deviceName)")
            out("Sync:      \(outcome.ok ? "ok" : outcome.warning ?? outcome.name)")
            out("Last sync: \(last.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "never")")
            out("Unsent:    \(session.unsent)")
            if session.refused > 0 { out("Refused:   \(session.refused) (changes the server didn't accept)") }
        }
        #endif
    }
}

#if canImport(Security)
struct Connect: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        abstract: "Connect this Mac's CLI to a server as a device of its own.",
        discussion: """
            Paste the setup link at the prompt (it isn't shown), or pipe it in: `pbpaste | bureau connect`. It comes \
            from Add a Device… in the Mac app's Settings › Devices (a setup code: the CLI registers as --name and waits \
            until you approve it there), or from `scripts/deploy.sh new-token <device>`, which copies a link with a \
            token to the clipboard. It's never taken as an argument, which would keep it in your shell history.

            Connecting as another device or to another server deletes the old local copy, so it's refused while \
            changes there haven't reached the server, unless --force.
            """)
    @OptionGroup var common: Common

    @Option(help: "This device's name when the link has a setup code: lowercase letters, digits and dashes.")
    var name: String?

    @Flag(help: "Connect even if changes made as the previous device haven't been sent; they're lost.")
    var force = false

    /// Only to refuse it: a link given here would already be in the shell history and `ps`.
    @Argument(help: .hidden)
    var refusedLink: String?

    @MainActor func execute() async throws {
        try requireOwner(common)
        if refusedLink != nil { throw CLIError.usage(SetupLinkInput.argumentRefused) }
        let setupLink = try SetupLinkInput.read()
        let link: SetupLink
        do { link = try SetupLink.parse(setupLink) } catch let e as Connection.SetupLinkError {
            throw CLIError.usage(e.description)
        }
        let env = common.environment
        let previous = try? env.keychain.load()
        let connection: Connection
        switch link {
        case .connection(let c):
            connection = c
        case .invitation(let invitation):
            // Before the setup code is used up. It's checked again below, under the name the approval gave.
            if let previous, previous.serverURL != invitation.serverURL || previous.deviceName != deviceName(for: invitation) {
                try await Session.checkNothingUnsent(previous, environment: env, force: force)
            }
            connection = try await register(invitation)
        }
        let (session, outcome) = try await Session.connect(connection, replacing: previous, environment: env, force: force,
                                                           save: env.keychain.save)
        let fresh = session.connection
        if let w = outcome.warning { warn("\(w); connected anyway, and it will sync when the server can be reached.") }
        let count = session.library.snapshot.todos.count
        if common.json {
            out(JSONOutput.string(StatusJSON(connected: true, server: fresh.serverURL.absoluteString, device: fresh.deviceName,
                                             sync: outcome.name, lastSync: session.lastSynced.map { ISO8601DateFormatter().string(from: $0) },
                                             unsent: session.unsent, refused: session.refused, database: env.replicaURL(fresh).path)))
        } else {
            out("Connected to \(fresh.serverURL.host() ?? "the server") as \(fresh.deviceName)" + (outcome.ok ? "; \(count) to-dos synced." : "."))
        }
    }

    private func deviceName(for invitation: Invitation) -> String {
        name ?? invitation.suggestedName ?? "cli-" + (Host.current().localizedName ?? "mac").lowercased()
            .unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(String.init).joined().prefix(30)
    }

    /// Registers with a setup code, shows the verification code on stderr and waits for approval.
    @MainActor private func register(_ invitation: Invitation) async throws -> Connection {
        let name = deviceName(for: invitation)
        guard DeviceName.isValid(name) else { throw CLIError.usage("--name takes lowercase letters, digits and dashes.") }
        do {
            let pending = try await DeviceRegistration.register(invitation, name: name, platform: .cli)
            if !pending.approved {
                let code = pending.verification.prefix(3) + " " + pending.verification.suffix(3)
                warn("Registered as \(name). Approve it in Bureau's Settings › Devices; check it shows the code \(code).")
                warn("Waiting for approval (Ctrl-C to give up)…")
            }
            return try await DeviceRegistration.waitForApproval(pending)
        } catch let e as DeviceRegistration.Failure {
            throw CLIError(.notConnected, e.errorDescription ?? "Registration failed.")
        } catch SealedClient.Failure.rateLimited {
            throw CLIError.failure("The server is busy; wait a minute and try again.")
        } catch let e as SealedClient.Failure {
            throw CLIError.failure("The server refused the registration (\(e)).")
        }
    }
}

struct TrashCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "trash",
        abstract: "The Trash: deleted to-dos, projects, areas and headings.",
        subcommands: [EmptyTrash.self])
}

struct EmptyTrash: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        commandName: "empty",
        abstract: "Delete everything in the Trash for good, on every device. It can't be undone.")
    @OptionGroup var common: Common

    @Flag(help: "Confirm: delete everything in the Trash for good.")
    var yes = false

    @MainActor func execute() async throws {
        guard yes else { throw CLIError.usage("Emptying the Trash can't be undone. Run `bureau trash empty --yes` to do it.") }
        let session = try await openAsOwner(common)
        let library = session.library
        let count = library.trashCount
        if count > 0 {
            library.emptyTrash()
            if let error = library.lastError { throw CLIError.failure(error) }
            await syncAfterWrite(session)
        }
        if common.json {
            out(JSONOutput.string(["deleted": count]))
        } else {
            out(count == 0 ? "The Trash is already empty." : "Deleted \(count) item\(count == 1 ? "" : "s") for good.")
        }
    }
}

struct Disconnect: ParsableCommand, Runnable {
    static let configuration = CommandConfiguration(
        abstract: "Forget the connection and delete this CLI's local copy.",
        discussion: "Refuses while changes haven't reached the server, unless --force.")
    @OptionGroup var common: Common

    @Flag(help: "Disconnect even if some changes haven't been sent.")
    var force = false

    @MainActor func execute() async throws {
        try requireOwner(common)
        let env = common.environment
        guard let connection = try? env.keychain.load() else { throw CLIError.notConnected }
        try await Session.checkNothingUnsent(connection, environment: env, force: force)
        do { try env.keychain.delete() } catch {
            throw CLIError.failure("Couldn't remove the connection from the Keychain (\(error)).")
        }
        Session.deleteData(for: connection, environment: env)
        if common.json {
            out(JSONOutput.string(StatusJSON(connected: false)))
        } else {
            out("Disconnected from \(connection.serverURL.host() ?? "the server").")
        }
    }
}
#endif
