import BureauCore
import BureauEngine
import BureauServerKit
import BureauWire
import Foundation
import Logging

/// `BureauServer` runs the server. Other commands:
///
///     BureauServer keygen <path> [--key-id N]   write a new private key (mode 0600) and print its key config
///     BureauServer key-config                   print the key config of $BUREAU_KEY_FILE (base64) and fingerprint
///     BureauServer remarkable-check <folder>    say what bringing in a tablet's folder would do, in counts, doing none of it
///     BureauServer admin …                      manage devices and agents in $BUREAU_DB, with the server running or not
///
/// Admin commands write to the same database as the running server, which reads tokens from it on every request, so
/// nothing needs a restart. Run them on the server itself: `docker exec bureau-server BureauServer admin …`.
func usage() -> Never {
    FileHandle.standardError.write(Data("""
        usage: BureauServer [serve]
               BureauServer keygen <path> [--key-id N]
               BureauServer key-config
               BureauServer remarkable-check <folder>
                   what bringing in the tablet's pages from there would do: counts and reasons only. Opens no database
                   and changes nothing. Leaves out what $BUREAU_REMARKABLE_SKIP says.
               BureauServer admin issue-setup-code [--url <server url>]
                   recovery: a setup code that makes an owner device with the whole library, no approval needed
               BureauServer admin new-token <device>
                   a device token with the whole library; prints only the token. Replaces the token of an active
                   device of that name.
               BureauServer admin devices
               BureauServer admin revoke <device>
               BureauServer admin new-agent-key <agent> --permissions <p,p,…> [--everything] [--area <uuid>]…
                   [--project <uuid>]… [--journal] [--unfiled] [--expires-days N] [--remote]
                   [--suggestions-a-day N] [--needs-you-a-day N] [--notes-a-day N] [--changes-a-day N]
                   another key for an existing agent needs the same permissions and lists, and keeps its limits
                   --remote: from the web too, at the address in $BUREAU_AGENTS_URL, which isn't sealed
                   permissions: \(Permission.allCases.map(\.rawValue).joined(separator: ", ")),
                   or read.todos for everyone's
               BureauServer admin agent-limits <agent> [--suggestions-a-day N] [--needs-you-a-day N] [--notes-a-day N] [--changes-a-day N]
               BureauServer admin allow <agent> <p,p,…>
                   lets it do more, with the lists and keys it has. Taking away is in Settings › Agents.
               BureauServer admin agents
                   each agent's limits and what it has used of them today
               BureauServer admin revoke-agent <agent>
               BureauServer admin restored
                   say that $BUREAU_DB was put back from a copy, so devices send what they've seen since. Only for a
                   copy that isn't one of the backups, which say so themselves; with the server stopped.
               BureauServer admin time-zone [<name>]
                   show or set the time zone daily limits and Nightly go by, such as Europe/London

        """.utf8))
    exit(64)
}

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func printKeyConfig(_ ring: KeyRing) {
    let config = ring.config
    print("key id:      \(config.keyID)")
    print("key config:  \(config.encoded.base64EncodedString())")
    print("fingerprint: \(config.fingerprint)")
}

let args = Array(CommandLine.arguments.dropFirst())
let env = ProcessInfo.processInfo.environment

do {
    switch args.first ?? "serve" {
    case "serve":
        LoggingSystem.bootstrap { label in
            var handler = StreamLogHandler.standardError(label: label)
            handler.logLevel = env["LOG_LEVEL"].flatMap(Logger.Level.init(rawValue:)) ?? .info
            return handler
        }
        let logger = Logger(label: "bureau")
        var config = try ServerConfig.fromEnvironment()
        do { config.apns = try .fromEnvironment() } catch { logger.error("notifications are off", metadata: ["reason": "\(error)"]) }
        let parts = try ServerParts(config: config, logger: logger)
        logger.info("starting", metadata: [
            "port": "\(config.port)", "devices": "\(config.devices.count)", "fingerprint": "\(config.keys.config.fingerprint)",
        ])
        if let web = config.webAgents {
            logger.info("a port for agents on the web, once it's turned on in Settings", metadata: ["port": "\(web.port)", "address": "\(web.url == nil ? "BUREAU_AGENTS_URL isn't set, so it can't be turned on" : "set")", "on": "\(parts.auth.webIsOn)"])
        }
        let tidying = Task { await parts.tidyDaily(logger: logger) }
        let watching = Task { await parts.watchNightly(logger: logger) }
        let importing = Task { await parts.remarkable?.watch(logger: logger) }
        let telling = Task { await parts.notices.run(parts.notifier) }
        defer { tidying.cancel(); watching.cancel(); importing.cancel(); telling.cancel() }
        try await buildApplication(parts, logger: logger).runService()
    case "keygen":
        guard args.count >= 2 else { usage() }
        var keyID: UInt8 = 1
        if let i = args.firstIndex(of: "--key-id") {
            guard i + 1 < args.count, let v = UInt8(args[i + 1]) else { usage() }
            keyID = v
        }
        let key = try KeyRing.generateKey(at: args[1])
        print("wrote \(args[1]) (mode 0600)")
        printKeyConfig(try KeyRing(current: (keyID, key)))
    case "key-config":
        guard let path = env["BUREAU_KEY_FILE"] else { fail("BUREAU_KEY_FILE is not set") }
        let keyID = env["BUREAU_KEY_ID"].flatMap(UInt8.init) ?? 1
        printKeyConfig(try KeyRing(current: (keyID, try KeyRing.readKey(at: path))))
    case "remarkable-check":
        guard args.count == 2 else { usage() }
        print(try RemarkableCheck.run(RemarkableSource(directory: args[1], skip: (env["BUREAU_REMARKABLE_SKIP"] ?? "").split(separator: ",").map(String.init))), terminator: "")
    case "admin":
        try admin(Array(args.dropFirst()))
    default:
        usage()
    }
} catch {
    fail("\(error)")
}

// MARK: Admin

func admin(_ args: [String]) throws {
    guard let command = args.first else { usage() }
    let rest = Array(args.dropFirst())
    let store = try ServerStore(path: env["BUREAU_DB"] ?? "bureau.sqlite", timeZone: ServerConfig.timeZone(env))
    let auth = try AuthStore(db: store.db)

    func option(_ name: String) -> String? {
        guard let i = rest.firstIndex(of: name) else { return nil }
        guard i + 1 < rest.count else { usage() }
        return rest[i + 1]
    }
    func options(_ name: String) -> [String] {
        rest.indices.filter { rest[$0] == name && $0 + 1 < rest.count }.map { rest[$0 + 1] }
    }
    /// Refuses options this command doesn't have: a misspelled `--expires-days` would make a key that never lapses.
    func only(flags: Set<String> = [], values: Set<String> = []) {
        var i = rest.first?.hasPrefix("-") == false ? 1 : 0
        while i < rest.count {
            guard flags.contains(rest[i]) || (values.contains(rest[i]) && i + 1 < rest.count && !rest[i + 1].hasPrefix("--")) else {
                fail("unknown or incomplete option \(rest[i])")
            }
            i += values.contains(rest[i]) ? 2 : 1
        }
    }
    /// The limits given, with what `base` has for one that isn't.
    func limits(_ base: AgentLimits) -> AgentLimits {
        func number(_ name: String, _ standard: Int) -> Int {
            guard let text = option(name) else { return standard }
            guard let n = Int(text) else { fail("\(name) must be a number") }
            return n
        }
        return AgentLimits(suggestions: number("--suggestions-a-day", base.suggestions), needsYou: number("--needs-you-a-day", base.needsYou),
                           notes: number("--notes-a-day", base.notes), changes: number("--changes-a-day", base.changes))
    }
    func positional() -> String {
        guard let first = rest.first, !first.hasPrefix("-") else { usage() }
        return first
    }

    switch command {
    case "issue-setup-code":
        only(values: ["--url"])
        let code = try auth.issueOwnerCode()
        let until = code.expiresAt.formatted(date: .omitted, time: .shortened)
        print("setup code: \(SetupCode.display(code.code))  (single use, until \(until))")
        print("It makes an owner device with the whole library, approved at once. A device of the same name is replaced.")
        if let url = option("--url") ?? env["BUREAU_PUBLIC_URL"], let keyFile = env["BUREAU_KEY_FILE"] {
            let keyID = env["BUREAU_KEY_ID"].flatMap(UInt8.init) ?? 1
            let config = try KeyRing(current: (keyID, try KeyRing.readKey(at: keyFile))).config
            let key = config.encoded.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            print("setup link: bureau://connect?u=\(url)&k=\(key)&c=\(code.code)")
            print("fingerprint: \(config.fingerprint)")
        }
    case "new-token":
        only()
        // stdout is the token and nothing else, so scripts can capture it.
        print(try auth.newDeviceToken(name: positional()))
    case "devices":
        for d in try auth.activeDevices() {
            let seen = d.lastSeen.map { $0.formatted(.iso8601) } ?? "never"
            print("\(d.name)\t\(d.owner ? "owner" : "scoped")\tlast seen \(seen)")
        }
    case "revoke":
        only()
        try auth.revoke(deviceNamed: positional())
        print("revoked")
    case "new-agent-key":
        only(flags: ["--everything", "--journal", "--unfiled", "--remote"], values: ["--permissions", "--area", "--project", "--expires-days", "--suggestions-a-day", "--needs-you-a-day", "--notes-a-day", "--changes-a-day"])
        let name = positional()
        guard let list = option("--permissions") else { usage() }
        var permissions: [Permission] = []
        for p in list.split(separator: ",") { permissions += Permission.named(String(p)) ?? { fail("unknown permission \(p)") }() }
        func uuids(_ flag: String) -> Set<UUID> {
            Set(options(flag).map { text in UUID(uuidString: text) ?? { fail("\(flag) needs a UUID") }() })
        }
        let scope = Scope(everything: rest.contains("--everything"), areas: uuids("--area"), projects: uuids("--project"),
                          journal: rest.contains("--journal"), unfiled: rest.contains("--unfiled"))
        let expires = option("--expires-days").map { days -> Date in
            guard let n = Double(days), n > 0 else { fail("--expires-days must be a positive number") }
            return Date().addingTimeInterval(n * 86400)
        }
        let limited = ["--suggestions-a-day", "--needs-you-a-day", "--notes-a-day", "--changes-a-day"].contains { option($0) != nil }
        do {
            print(try auth.createAgentKey(CreateAgentKeyRequest(name: name, permissions: permissions, scope: scope, expiresAt: expires,
                                                                limits: limited ? limits(auth.agentLimits()[name] ?? .standard) : nil,
                                                                remote: rest.contains("--remote") ? true : nil)).key)
        } catch AuthError.invalid(let why) {
            fail(why)
        } catch AuthError.agentDiffers {
            fail("\(name) already exists with other permissions, lists or limits; ask for the same ones, or run revoke-agent first")
        }
    case "agent-limits":
        only(values: ["--suggestions-a-day", "--needs-you-a-day", "--notes-a-day", "--changes-a-day"])
        let name = positional()
        guard let now = try auth.agentLimits()[name] else { fail("there's no agent called that") }
        try auth.setLimits(agent: name, limits(now))
        print("set")
    case "allow":
        guard rest.count == 2 else { usage() }
        let more = rest[1].split(separator: ",").flatMap { p in Permission.named(String(p)) ?? { fail("unknown permission \(p)") }() }
        guard let has = try auth.permissions(ofAgent: rest[0]) else { fail("there's no agent called that") }
        for one in more { if let needs = one.needs, !has.union(more).contains(needs) { fail("\(one.rawValue) needs \(needs.rawValue) too") } }
        print("\(rest[0]) may now: \(try auth.allow(more, agent: rest[0]).map(\.rawValue).joined(separator: ", "))")
    case "agents":
        only()
        for (name, l) in try auth.agentLimits().sorted(by: { $0.key < $1.key }) {
            let u = try store.usage(of: name)
            print("\(name)\tsuggestions \(u.suggestions)/\(l.suggestions) (\(u.blockedSuggestions) blocked)\tneeds you \(u.needsYou)/\(l.needsYou) (\(u.blockedNeedsYou) blocked)\tnotes \(u.notes)/\(l.notes) (\(u.blockedNotes) blocked)\tchanges \(u.changes)/\(l.changes) (\(u.blockedChanges) blocked)")
        }
    case "restored":
        only()
        // Opening the store has already done it for a backup that's marked.
        if !store.beganAfterRestore { try store.beginAfterRestore() }
        print("devices will send back what they've seen since this copy was made")
    case "time-zone":
        only()
        if let name = rest.first {
            guard let zone = TimeZone(identifier: name) else { fail("no time zone is called that; use a name like Europe/London") }
            try store.setTimeZone(zone)
        }
        print(try store.timeZone()?.identifier ?? "UTC (none set)")
    case "revoke-agent":
        only()
        try auth.revoke(agent: positional())
        print("revoked")
    default:
        usage()
    }
}
