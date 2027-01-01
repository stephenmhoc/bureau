import BureauAgent
import BureauClient
import BureauCore
import BureauEngine
@testable import BureauServerKit
import Crypto
import Foundation
import Hummingbird
import HummingbirdTesting
import Logging
import NIOCore
import NIOPosix
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The plain endpoint for agents on the web, over real HTTP.
@Suite struct WebAgentTests {
    struct Web {
        let parts: ServerParts, config: WebAgentsConfig

        init(rateLimits: RateLimits = RateLimits(), proxies: [String] = [], path: String? = nil, _ change: (inout WebAgentsConfig) -> Void = { _ in }) throws {
            let keys = try KeyRing(current: (id: 7, privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation))
            var config = WebAgentsConfig(port: 0, url: URL(string: "https://agents.example.com/mcp"))
            change(&config)
            self.config = config
            parts = try ServerParts(config: ServerConfig(keys: keys, devices: DeviceRegistry([.init(name: "mac", tokenSHA256: DeviceRegistry.hash(token: "token-for-mac"))]),
                                                         databasePath: path, host: "127.0.0.1", port: 0, waitTimeout: .seconds(2), trustedProxies: TrustedProxies(proxies), rateLimits: rateLimits, webAgents: config))
            try parts.auth.setWeb(true)
        }

        func run(_ body: @Sendable @escaping (Client) async throws -> Void) async throws {
            try await buildWebAgents(parts, config).test(.live) { try await body(Client(port: try #require($0.port))) }
        }

        func key(_ name: String = "muse", _ permissions: [Permission] = may("read.todos", "create.todos"), scope: Scope = .all, limits: AgentLimits? = nil, remote: Bool = true, replaces: Bool? = nil) throws -> String {
            try parts.auth.createAgentKey(CreateAgentKeyRequest(name: name, permissions: permissions, scope: scope, limits: limits, remote: remote, replaces: replaces)).key
        }

        @discardableResult
        func todo(_ title: String, in area: UUID? = nil) throws -> RecordRef {
            let ref = RecordRef(.todo, .v7())
            var fields: Fields = ["title": .string(title), "state": "open"]
            fields["area"] = area.map(Value.ref)
            try change(.create(fields), ref)
            return ref
        }

        func change(_ kind: Op.Kind, _ ref: RecordRef) throws {
            let ms = UInt64(Date().timeIntervalSince1970 * 1000)
            let result = try parts.store.push([Op(actor: .user(device: "mac"), record: ref, kind: kind, clock: HLC(millis: ms, counter: 0, node: "mac"))], as: .device(name: "mac", scope: .all))
            #expect(result.values.allSatisfy { $0.seq != nil })
        }
    }

    struct Answer: Sendable {
        var status: Int, headers: [String: String], body: Data
        var json: Fields { if case .object(let f)? = try? JSONDecoder().decode(Value.self, from: body) { f } else { [:] } }
        var result: Fields { if case .object(let f)? = json["result"] { f } else { [:] } }
        var error: Int64? { if case .object(let f)? = json["error"] { f["code"]?.int } else { nil } }
        /// What the tool said.
        var text: String {
            guard case .array(let c)? = result["content"], case .object(let f)? = c.first else { return "" }
            return f["text"]?.string ?? ""
        }
        var failed: Bool { result["isError"] == true }
        var tools: [String] {
            guard case .array(let t)? = result["tools"] else { return [] }
            return t.compactMap { if case .object(let f) = $0 { f["name"]?.string } else { nil } }
        }
    }

    struct Client: Sendable {
        let port: Int
        static let modern = "2026-07-28"

        func send(_ body: String, key: String?, method: String = "POST", path: String = "/mcp", headers: [String: String] = [:]) async throws -> Answer {
            var r = URLRequest(url: URL(string: "http://localhost:\(port)\(path)")!)
            r.httpMethod = method
            if method == "POST" { r.httpBody = Data(body.utf8) }
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            if let key { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await URLSession.shared.data(for: r)
            let http = response as! HTTPURLResponse
            var out: [String: String] = [:]
            for (k, v) in http.allHeaderFields { out["\(k)".lowercased()] = "\(v)" }
            return Answer(status: http.statusCode, headers: out, body: data)
        }

        static func json(_ v: Fields) -> String { String(decoding: try! JSONEncoder().encode(Value.object(v)), as: UTF8.self) }

        /// As clients that shake hands first do, after they have.
        func legacy(_ method: String, _ params: Fields = [:], key: String?) async throws -> Answer {
            try await send(Self.json(["jsonrpc": "2.0", "id": 1, "method": .string(method), "params": .object(params)]), key: key, headers: ["MCP-Protocol-Version": "2025-11-25"])
        }

        func modern(_ method: String, _ params: Fields = [:], key: String?, headers: [String: String] = [:]) async throws -> Answer {
            var params = params, all = ["MCP-Protocol-Version": Self.modern, "Mcp-Method": method]
            params["_meta"] = .object(["io.modelcontextprotocol/protocolVersion": .string(Self.modern), "io.modelcontextprotocol/clientCapabilities": .object([:])])
            all["Mcp-Name"] = params["name"]?.string
            all.merge(headers) { $1 }
            return try await send(Self.json(["jsonrpc": "2.0", "id": "a", "method": .string(method), "params": .object(params)]), key: key, headers: all)
        }

        func call(_ tool: String, _ arguments: Fields = [:], key: String?) async throws -> Answer {
            try await modern("tools/call", ["name": .string(tool), "arguments": .object(arguments)], key: key)
        }
    }

    @Test func handshakeThenTools() async throws {
        let web = try Web(), key = try web.key()
        try web.todo("Buy milk")
        try await web.run { c in
            // As the official SDKs open: initialize without a version header, a notification, then requests with one.
            let hello = try await c.send(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}"#, key: key)
            #expect(hello.status == 200 && hello.result["protocolVersion"] == "2025-06-18" && hello.headers["content-type"] == "application/json")
            #expect(hello.headers["mcp-session-id"] == nil && hello.headers["access-control-allow-origin"] == nil)
            let ready = try await c.send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#, key: key, headers: ["MCP-Protocol-Version": "2025-06-18"])
            #expect(ready.status == 202 && ready.body.isEmpty)
            #expect(try await c.legacy("ping", key: key).status == 200)
            let tools = try await c.legacy("tools/list", key: key).tools
            #expect(tools.contains("today") && !tools.contains("write_journal"))
            let list = try await c.legacy("tools/call", ["name": "list", "arguments": .object(["list": "inbox"])], key: key)
            #expect(list.status == 200 && !list.failed && list.text.contains("Buy milk"))
            #expect(try await c.legacy("nonsense", key: key).status == 200)
            #expect(try await c.send(#"{"jsonrpc":"2.0","id":1,"method":"ping"}"#, key: key, headers: ["MCP-Protocol-Version": "2024-11-05"]).error == -32022)
        }
    }

    @Test func requestsThatStandAlone() async throws {
        let web = try Web(), key = try web.key()
        try web.todo("Buy milk")
        try await web.run { c in
            let about = try await c.modern("server/discover", key: key)
            #expect(about.status == 200 && about.result["resultType"] == "complete")
            #expect(try await c.modern("tools/list", key: key).tools.contains("list"))
            #expect(try await c.call("list", ["list": "inbox"], key: key).text.contains("Buy milk"))
            let encoded = "=?base64?\(Data("today".utf8).base64EncodedString())?="
            #expect(try await c.modern("tools/call", ["name": "today"], key: key, headers: ["Mcp-Name": encoded]).status == 200)

            let unknown = try await c.modern("nonsense", key: key)
            #expect(unknown.status == 404 && unknown.error == -32601)
            for wrong in [["Mcp-Method": "tools/list"], ["Mcp-Name": "list"], ["MCP-Protocol-Version": "2025-11-25"], ["Mcp-Name": "=?base64?!?="]] {
                let r = try await c.modern("tools/call", ["name": "today"], key: key, headers: wrong)
                #expect(r.status == 400 && r.error == -32020 && r.json["id"] == "a", "\(wrong)")
            }
            let meta = #""_meta":{"io.modelcontextprotocol/protocolVersion":"2030-01-01","io.modelcontextprotocol/clientCapabilities":{}}"#
            let later = try await c.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{\#(meta)}}"#, key: key, headers: ["MCP-Protocol-Version": "2030-01-01", "Mcp-Method": "tools/list"])
            #expect(later.status == 400 && later.error == -32022)
            let bare = try await c.send(#"{"jsonrpc":"2.0","id":1,"method":"tools/list","params":{"_meta":{"io.modelcontextprotocol/protocolVersion":"2026-07-28"}}}"#, key: key,
                                        headers: ["MCP-Protocol-Version": "2026-07-28", "Mcp-Method": "tools/list"])
            #expect(bare.status == 400 && bare.error == -32602)
        }
        #expect(MCPHTTP.modern == (await MCPServer.modern))
        #expect(MCPHTTP.legacy == (await MCPServer.legacy))
    }

    @Test func onlyAgentsAllowedHereGetIn() async throws {
        let web = try Web { $0.unknownKeys = .init(capacity: 1000, perSecond: 1) }
        let key = try web.key(), sealed = try web.key("claude-code", remote: false), device = try web.parts.auth.newDeviceToken(name: "phone")
        try await web.run { c in
            #expect(try await c.call("today", key: key).status == 200)
            var refusals: [Answer] = []
            for wrong in [nil, device, "token-for-mac", "", "bur_short", AuthStore.randomToken(prefix: "bur_"), String(key.dropLast()) + "!", key + "x"] {
                refusals.append(try await c.call("today", key: wrong))
            }
            for r in refusals {
                #expect(r.status == 401 && r.json == refusals[0].json)
                #expect(r.headers["www-authenticate"]?.hasSuffix(#"resource_metadata="https://agents.example.com/.well-known/oauth-protected-resource/mcp""#) == true)
                #expect(Set(r.headers.keys) == Set(refusals[0].headers.keys))
            }
            // Whoever has a real key hears what's wrong with it, and its agent doesn't look connected for having tried.
            let other = try await c.call("today", key: sealed)
            #expect(other.status == 401 && other.json["error_description"]?.string?.contains("on a computer") == true)
            #expect(try web.parts.auth.list(caller: UUID()).agents.first { $0.name == "claude-code" }?.lastUsed == nil)
            let old = try web.parts.auth.createAgentKey(CreateAgentKeyRequest(name: "muse", permissions: may("read.todos", "create.todos"), scope: .all, expiresAt: Date().addingTimeInterval(1))).key
            try await Task.sleep(for: .seconds(1.1))
            #expect(try await c.call("today", key: old).json["error_description"]?.string?.contains("expired") == true)
            // In the address it's no key at all.
            #expect(try await c.send("{}", key: nil, path: "/mcp?token=\(key)").status == 401)
            try web.parts.auth.revoke(agent: "muse")
            #expect(try await c.call("today", key: key).status == 401)
        }
    }

    @Test func everythingElseIsRefusedCheaply() async throws {
        let web = try Web(), key = try web.key()
        try await web.run { c in
            for method in ["GET", "DELETE", "PUT", "OPTIONS"] {
                let r = try await c.send("", key: key, method: method)
                #expect(r.status == 405 && r.headers["allow"] == "POST" && r.body.isEmpty)
            }
            for path in ["/", "/x", "/healthz", "/key-config", "/v1/sync/pull", "/mcp/", "/.well-known/openid-configuration", "/.well-known/oauth-protected-resource/x", "/authorize/", "/token/x"] {
                #expect(try await c.send("{}", key: key, path: path).status == 404)
                #expect(try await c.send("", key: nil, method: "GET", path: path).status == 404)
            }
            let ping = #"{"jsonrpc":"2.0","id":1,"method":"ping"}"#
            func status(_ headers: [String: String], _ body: String = ping) async throws -> Int { try await c.send(body, key: key, headers: headers).status }
            #expect(try await status(["Origin": "https://evil.example"]) == 403)
            #expect(try await status(["Origin": "null"]) == 403)
            #expect(try await status(["Origin": "https://agents.example.com"]) == 200)
            #expect(try await status(["CF-Connecting-IP": "203.0.113.9", "CF-Ray": "x"]) == 200)
            #expect(try await status(["Content-Type": "text/plain"]) == 415)
            #expect(try await status(["Content-Type": "application/json; charset=utf-8"]) == 200)
            #expect(try await status(["Accept": "text/event-stream"]) == 406)
            #expect(try await status(["Accept": "*/*"]) == 200)
            for bad in ["", "{", "[]", "[\(ping)]", "null", #"{"jsonrpc":"2.0","id":null,"method":"ping"}"#, String(repeating: "[", count: 100_000)] {
                #expect(try await status([:], bad) == 400)
            }
            #expect(try await status([:], #"{"jsonrpc":"2.0","id":1,"method":"ping","params":{"x":"\#(String(repeating: "a", count: MCPHTTP.maxBodyBytes))"}}"#) == 413)
        }
    }

    /// Reads nothing of a stranger's body, and doesn't wait for one that never comes.
    @Test func bodiesThatDribble() async throws {
        let web = try Web { $0.bodyTimeout = .milliseconds(300) }, key = try web.key()
        try await web.run { c in
            for (key, status) in [("bur_nobody", "401"), (key, "408")] {
                let start = ContinuousClock.now
                let answer = try await raw(port: c.port, "POST /mcp HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nAuthorization: Bearer \(key)\r\nContent-Length: 1000\r\n\r\n{")
                #expect(answer.hasPrefix("HTTP/1.1 \(status)"))
                #expect(ContinuousClock.now - start < .seconds(10))
            }
            // Signing in reads a little from anyone, but not for long.
            for (length, status) in [("100", "408"), ("20000", "413")] {
                let answer = try await raw(port: c.port, "POST /token HTTP/1.1\r\nHost: x\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: \(length)\r\n\r\ng")
                #expect(answer.hasPrefix("HTTP/1.1 \(status)"))
            }
            let chunk = String(repeating: "a", count: 1 << 20), chunks = String(repeating: "100000\r\n\(chunk)\r\n", count: 3)
            let answer = try await raw(port: c.port, "POST /mcp HTTP/1.1\r\nHost: x\r\nContent-Type: application/json\r\nAuthorization: Bearer \(key)\r\nTransfer-Encoding: chunked\r\n\r\n\(chunks)0\r\n\r\n")
            #expect(answer.hasPrefix("HTTP/1.1 413"))
        }
    }

    /// Sends bytes and returns what comes back until the server closes the connection.
    func raw(port: Int, _ text: String) async throws -> String {
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton).connect(host: "localhost", port: port) { channel in
            channel.eventLoop.makeCompletedFuture { try NIOAsyncChannel<ByteBuffer, ByteBuffer>(wrappingChannelSynchronously: channel) }
        }
        return try await channel.executeThenClose { inbound, outbound in
            try? await outbound.write(ByteBuffer(string: text))
            var out = ""
            do { for try await part in inbound { out += String(buffer: part) } } catch {}
            return out
        }
    }

    @Test func strangersCantLockAnAgentOut() async throws {
        let web = try Web { $0.unknownKeys = .init(capacity: 3, perSecond: 0.01); $0.keysReadAgain = 0.3 }, key = try web.key()
        try await web.run { c in
            var last = 0
            for _ in 0..<6 { last = try await c.call("today", key: AuthStore.randomToken(prefix: "bur_")).status }
            #expect(last == 429)
            // Never used before, but there when the server started.
            #expect(try await c.call("today", key: key).status == 200)
            // Made in the middle of it.
            let new = try web.key("duet")
            try await Task.sleep(for: .seconds(0.4))
            #expect(try await c.call("today", key: new).status == 200)
        }
    }

    @Test func eachAgentHasItsOwnRate() async throws {
        var limits = RateLimits()
        limits.perCaller = .init(capacity: 6, perSecond: 0.01)
        let web = try Web(rateLimits: limits), key = try web.key(), other = try web.key("duet")
        try await web.run { c in
            var last: Answer?
            for _ in 0..<8 { last = try await c.legacy("ping", key: key) }
            #expect(last?.status == 429 && last?.headers["retry-after"] != nil)
            #expect(try await c.legacy("ping", key: other).status == 200)
        }
    }

    /// A pause, a narrower scope, other permissions and another key all show on the very next request.
    @Test func whatChangesShowsAtOnce() async throws {
        let web = try Web(), work = UUID(), home = UUID()
        try web.change(.create(["title": "Work"]), RecordRef(.area, work))
        try web.change(.create(["title": "Home"]), RecordRef(.area, home))
        try web.todo("Quarterly report", in: work)
        try web.todo("Call the doctor", in: home)
        let key = try web.key(scope: Scope(areas: [work, home]))
        try await web.run { c in
            let auth = web.parts.auth
            #expect(try await c.call("list", ["list": "Home"], key: key).text.contains("doctor"))

            try auth.setPaused(agent: "muse", true)
            let paused = try await c.call("list", ["list": "Home"], key: key)
            #expect(paused.status == 200 && paused.failed && paused.text.contains("paused") && !paused.text.contains("doctor"))
            #expect(try await c.call("add_todo", ["title": "x"], key: key).failed)
            try auth.setPaused(agent: "muse", false)
            #expect(try await c.call("list", ["list": "Home"], key: key).text.contains("doctor"))

            try auth.setAccess(agent: "muse", permissions: may("read.todos", "create.todos"), scope: Scope(areas: [work]))
            #expect(try await c.call("list", ["list": "Home"], key: key).failed)
            #expect(!(try await c.call("find", ["query": "doctor"], key: key).text.contains("doctor")))
            #expect(try await c.call("list", ["list": "Work"], key: key).text.contains("Quarterly"))

            try auth.setAccess(agent: "muse", permissions: may("create.todos"), scope: Scope(areas: [work]))
            #expect(!(try await c.modern("tools/list", key: key).tools.contains("list")))
            #expect(try await c.call("list", ["list": "Work"], key: key).error == -32602)

            let new = try web.key("muse", may("create.todos"), scope: Scope(areas: [work]), replaces: true)
            #expect(try await c.modern("tools/list", key: key).status == 401)
            #expect(try await c.modern("tools/list", key: new).status == 200)
        }
    }

    /// Allowed on the server while it's connected, with the key it has.
    @Test func lettingOneEditMyToDosShowsAtOnce() async throws {
        let web = try Web(), key = try web.key("muse", may("read.todos", "create.todos", "update.todos.own")), todo = try web.todo("Pick up the cake"), auth = web.parts.auth
        try await web.run { c in
            let edit: Fields = ["id": .ref(todo.id), "title": "Pick up the cake at noon"]
            #expect(try await c.call("update_todo", edit, key: key).failed)
            let all = try auth.allow(may("update.todos.yours", "update.todos.others"), agent: "muse")
            #expect(Set(all) == may("read.todos", "create.todos", "update.todos"))
            let done = try await c.call("update_todo", edit, key: key)
            #expect(!done.failed, "\(done.text)")
            #expect(try web.parts.store.record(todo)?.fields["title"] == "Pick up the cake at noon")
            // And taken away in Settings.
            try auth.setAccess(agent: "muse", permissions: may("read.todos", "create.todos", "update.todos.own"), scope: .all)
            #expect(try await c.call("update_todo", ["id": .ref(todo.id), "title": "No"], key: key).failed)
            #expect(try web.parts.store.record(todo)?.fields["title"] == "Pick up the cake at noon")
        }
        #expect(try auth.permissions(ofAgent: "nobody") == nil)
        #expect(throws: AuthError.self) { try auth.allow(may("read.todos"), agent: "nobody") }
    }

    /// Changes go through the same checks as a sealed agent's, under a session that undoes together.
    @Test func changesAreTheAgentsAndCanBeUndone() async throws {
        let web = try Web(), key = try web.key(limits: AgentLimits(suggestions: 2, needsYou: 0, notes: 0))
        try await web.run { c in
            #expect(!(try await c.call("add_todo", ["title": "One"], key: key).failed))
            #expect(!(try await c.legacy("tools/call", ["name": "add_todo", "arguments": .object(["title": "Two"])], key: key).failed))
            let third = try await c.call("add_todo", ["title": "Three"], key: key)
            #expect(third.failed && web.parts.store.usageOrNil(of: "muse")?.suggestions == 2)

            let pull = try web.parts.store.pull(PullRequest(since: 0), as: .device(name: "mac", scope: .all))
            let made = pull.records.filter { $0.ref.type == .todo }
            #expect(made.count == 2)
            let sessions = Set(made.compactMap(\.createdBy.sessionID))
            #expect(sessions.count == 1 && sessions.first?.hasPrefix("default-") == true && made.allSatisfy { $0.createdBy.agentName == "muse" })
            let session = try #require(sessions.first)
            try web.change(.undoSession(session), .session(session, of: "muse"))
            #expect(try made.allSatisfy { try web.parts.store.record($0.ref)?.deleted == true })
            #expect(try await c.call("activity", key: key).status == 200)
        }
    }

    @Test func twoAgentsAtOnceKeepApart() async throws {
        let web = try Web { $0.limits.running = 2; $0.limits.kept = 3; $0.open = 30 }
        let areas = (0..<5).map { _ in UUID() }
        var keys: [String] = []
        for (i, area) in areas.enumerated() {
            try web.change(.create(["title": .string("Area\(i)")]), RecordRef(.area, area))
            for n in 0..<20 { try web.todo("secret\(i) number \(n)", in: area) }
            keys.append(try web.key("agent-\(i)", scope: Scope(areas: [area])))
        }
        try await web.run { [keys] c in
            try await withThrowingTaskGroup(of: Void.self) { group in
                for round in 0..<30 {
                    let i = round % keys.count
                    group.addTask {
                        let r = try await c.call("find", ["query": "secret", "limit": 100], key: keys[i])
                        #expect(r.status == 200 && r.text.contains("secret\(i) "))
                        for other in 0..<keys.count where other != i { #expect(!r.text.contains("secret\(other)")) }
                    }
                }
                try await group.waitForAll()
            }
        }
    }

    /// Each is a whole library in memory, so however many ask at once, there are never more than fit.
    @Test func neverMoreInMemoryThanFit() async throws {
        let web = try Web(), responder = try WebAgents(web.parts, web.config, logger: Logger(label: "test"))
        try web.todo("one")
        let keys = try (0..<8).map { try web.key("agent-\($0)") }
        guard case .request(let request) = MCPHTTP.read(Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"today"}}"#.utf8),
                                                        .init(origin: nil, contentType: "application/json", accept: nil, version: nil, method: nil, name: nil)) else { Issue.record("not a request"); return }
        try await withThrowingTaskGroup(of: Int.self) { [auth = web.parts.auth] group in
            for i in 0..<40 {
                let key = keys[i % keys.count]
                group.addTask {
                    let reply = try await responder.agents.answer(request, for: "agent-\(i % 8)", key: key) {
                        if case .agent(let policy, _)? = try auth.caller(forToken: key, web: true)?.principal { policy } else { nil }
                    }
                    #expect(reply?.status == 200)
                    return await responder.agents.kept.count
                }
            }
            for try await kept in group { #expect(kept <= web.config.limits.kept) }
        }
    }

    /// After a restart, agents that were here lately find their library read, and still only what they may see then.
    @Test func preparedBeforeTheyAsk() async throws {
        let web = try Web(), open = UUID(), closed = UUID()
        for area in [open, closed] { try web.change(.create(["title": "Area"]), RecordRef(.area, area)) }
        try web.todo("see this one", in: open)
        try web.todo("see that one", in: closed)
        let key = try web.key(scope: Scope(areas: [open, closed]))
        _ = try web.key("duet")
        let responder = try WebAgents(web.parts, web.config, logger: Logger(label: "test"))
        await responder.prepare()
        #expect(await responder.agents.kept.isEmpty)
        _ = try web.parts.auth.caller(forToken: key, web: true)
        await responder.prepare()
        #expect(await responder.agents.kept == ["muse"])

        // What was read then doesn't outlive the access it was read under.
        try web.parts.auth.setAccess(agent: "muse", permissions: may("read.todos"), scope: Scope(areas: [open]))
        let call = #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"find","arguments":{"query":"see"}}}"#
        guard case .request(let request) = MCPHTTP.read(Data(call.utf8), .init(origin: nil, contentType: "application/json", accept: nil, version: nil, method: nil, name: nil)) else { Issue.record("not a request"); return }
        let reply = try await responder.agents.answer(request, for: "muse", key: key) { [auth = web.parts.auth] in
            if case .agent(let policy, _)? = try auth.caller(forToken: key, web: true)?.principal { policy } else { nil }
        }
        #expect(reply?.body?.contains("see this one") == true && reply?.body?.contains("see that one") == false)
    }

    /// The server names the sessions here, so an agent's own progress mustn't look like another conversation's.
    @Test func anAgentGoesOnWithItsOwnWork() async throws {
        let web = try Web(), key = try web.key("muse", may("read.todos", "create.todos", "update.todos.own", "delete.todos.own", "complete.todos.own")), todo = try web.todo("Find a dentist")
        try web.change(.set(["assignee": "muse"]), todo)
        try await web.run { c in
            for step in ["Looking", "Two to choose from"] {
                let r = try await c.call("start_todo", ["id": .ref(todo.id), "progress": .string(step)], key: key)
                #expect(!r.failed && r.text.contains(#""done":true"#), "\(r.text)")
            }
            #expect(try web.parts.store.record(todo)?.fields["progress"] == "Two to choose from")
        }
    }

    @Test func twoAgentsAddingTheSameAtOnce() async throws {
        let web = try Web(), keys = try ["muse", "duet"].map { try web.key($0, may("read.todos", "create.todos", "update.todos.own", "delete.todos.own")) }
        try await web.run { c in
            for round in 0..<5 {
                let said = try await withThrowingTaskGroup(of: String.self) { group in
                    for key in keys { group.addTask { try await c.call("add_todo", ["title": .string("Call bank \(round)")], key: key).text } }
                    return try await group.reduce(into: [String]()) { $0.append($1) }
                }
                #expect(said.count { $0.contains("It was there already, added by ") } == 1, "\(said)")
            }
            let todos = try web.parts.store.pull(PullRequest(since: 0), as: .device(name: "mac", scope: .all)).records.filter { $0.ref.type == .todo }
            #expect(todos.count == 5)
        }
    }

    @Test func aPictureIsForWhoMaySeeItsNote() async throws {
        let blobs = Blobs(), parts = try blobs.parts()
        try parts.auth.setWeb(true)
        try await blobs.run(parts) { url in
            let mac = try Harness.replica("mac"), macClient = Blobs.client(parts, url, "token-for-mac")
            let picture = Data((0..<100_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }), blob = try Blob.seal(picture)
            let (_, id) = try await Blobs.attach(blob, size: picture.count, mac, macClient)
            func download(_ name: String, _ scope: Scope) async throws -> Data {
                let key = try parts.auth.createAgentKey(CreateAgentKeyRequest(name: name, permissions: may("read.notes"), scope: scope, remote: true)).key
                guard case .agent(let policy, _)? = try parts.auth.caller(forToken: key, web: true)?.principal else { return Data() }
                let transport = InProcessTransport(parts, policy: policy)
                transport.use(key: key)
                return try await transport.download(attachment: id)
            }
            await #expect(throws: SealedClient.Failure.self) { try await download("early", .all) }
            try await macClient.upload(blob.ciphertext, for: id)
            #expect(try Blob.open(try await download("muse", .all), id: blob.id, key: blob.key) == picture)
            await #expect(throws: SealedClient.Failure.self) { try await download("duet", Scope(areas: [UUID()])) }
        }
    }

    /// Access that changes in the middle of a request: what's read from then on is under other rules, so none of it is kept.
    @Test func accessThatChangesMidRequest() async throws {
        let web = try Web(), key = try web.key(), todo = RecordRef(.todo, .v7())
        let old = AgentPolicy(name: "muse", permissions: may("read.todos"), scope: .all)
        let op = Op(actor: .agent(agent: "muse", session: "default"), record: todo, kind: .create(["title": "x", "state": "suggested"]),
                    clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "a"))
        func push(expecting policy: AgentPolicy?) async throws -> Int {
            let request = BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: Wire.Route.push, headers: [
                (Wire.Header.authorization, "Bearer \(key)"), (Wire.Header.time, String(Int64(Date().timeIntervalSince1970 * 1000))), (Wire.Header.requestID, UUID().uuidString),
            ], body: try JSONEncoder().encode(PushRequest(ops: [op])))
            let response = await web.parts.inner.handle(request, expecting: policy)
            return response.status
        }
        #expect(try await push(expecting: old) == InnerRouter.accessChanged)
        #expect(try web.parts.store.record(todo) == nil)
        #expect(try await push(expecting: nil) == 200)
        #expect(try web.parts.store.record(todo) != nil)
    }

    @Test func offUnlessThereIsAPort() throws {
        func config(_ env: [String: String]) throws -> WebAgentsConfig? { try WebAgentsConfig.fromEnvironment(env, sealedPort: 8080) }
        #expect(try config([:]) == nil)
        #expect(try config(["BUREAU_AGENTS_PORT": "", "BUREAU_AGENTS_URL": "https://a.example/mcp"]) == nil)
        #expect(try config(["BUREAU_AGENTS_PORT": "8081"])?.url == nil)
        #expect(try config(["BUREAU_AGENTS_PORT": "8081", "BUREAU_AGENTS_URL": "https://a.example:8443"])?.url?.absoluteString == "https://a.example:8443/mcp")
        for bad in [["BUREAU_AGENTS_PORT": "8080"], ["BUREAU_AGENTS_PORT": "x"], ["BUREAU_AGENTS_PORT": "8081", "BUREAU_AGENTS_URL": "http://a.example/mcp"],
                    ["BUREAU_AGENTS_PORT": "8081", "BUREAU_AGENTS_URL": "https://a.example/mcp?key=1"],
                    ["BUREAU_AGENTS_PORT": "8081", "BUREAU_AGENTS_URL": "https://a.example/mcp", "BUREAU_AGENTS_ALSO_URL": "https://b.example/other"]] {
            #expect(throws: ConfigError.self) { try config(bad) }
        }
    }

    /// The sealed port has no such route, and says where agents go only to my own devices.
    @Test func theSealedPortNeverServesIt() async throws {
        let web = try Web(), key = try web.key()
        try await buildApplication(web.parts).test(.live) { client in
            let port = try #require(client.port)
            #expect(try await Client(port: port).modern("tools/list", key: key).status == 404)
            let mac = SealedClient(baseURL: URL(string: "http://localhost:\(port)")!, keyConfig: web.parts.config.keys.config, token: "token-for-mac")
            let list = try await mac.devices()
            #expect(list.agentAddress == "https://agents.example.com/mcp" && list.agentWeb == true && list.agents.first?.remote == true)
        }
    }

    /// The switch in Settings: from then on nobody gets in, whatever they have, and all are told the same.
    @Test func offAndOnAgainFromSettings() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "b.sqlite").path, web = try Web(path: path), key = try web.key()
        try await buildApplication(web.parts).test(.live) { sealed in
            let url = URL(string: "http://localhost:\(try #require(sealed.port))")!, config = web.parts.config.keys.config
            let mac = SealedClient(baseURL: url, keyConfig: config, token: "token-for-mac")
            try await web.run { agent in
                #expect(try await agent.modern("tools/list", key: key).status == 200)
                try await mac.setAgentWeb(false)
                for k in [key, "bur_" + String(repeating: "x", count: 43), nil] {
                    let answer = try await agent.modern("tools/list", key: k)
                    #expect(answer.status == 503 && answer.json["error"] == "off")
                }
                #expect(try await agent.send("", key: nil, method: "GET").status == 503)
                let list = try await mac.devices()
                #expect(list.agentWeb == false && list.agentAddress == nil && list.agents.first?.remote == true)
                #expect(try AuthStore(db: web.parts.store.db).webIsOn == false, "after a restart too")

                try await mac.setAgentWeb(true)
                #expect(try await agent.modern("tools/list", key: key).status == 200)
                #expect(try await mac.devices().agentAddress != nil)
                #expect(try AuthStore(db: web.parts.store.db).webIsOn)
            }
            // Not an agent's to change, its own way in least of all.
            await #expect(throws: SealedClient.Failure.self) { try await SealedClient(baseURL: url, keyConfig: config, token: key).setAgentWeb(false) }
            // Nor a device's that has only some of the library.
            let scoped = try web.parts.auth.newDeviceToken(name: "work-laptop", scope: Scope(areas: [UUID()]))
            await #expect(throws: SealedClient.Failure.self) { try await SealedClient(baseURL: url, keyConfig: config, token: scoped).setAgentWeb(false) }
            #expect(web.parts.auth.webIsOn)
        }
    }

    /// An agent's request takes several steps, and none of them is taken once it's off.
    @Test func offInTheMiddleOfARequest() async throws {
        let web = try Web(), key = try web.key("muse", may("read.todos", "create.todos", "update.todos.own", "delete.todos.own"))
        guard case .agent(let policy, _)? = try web.parts.auth.caller(forToken: key, web: true)?.principal else {
            Issue.record("no agent")
            return
        }
        let transport = InProcessTransport(web.parts, policy: policy)
        transport.use(key: key)
        _ = try await transport.pull(PullRequest(since: 0))
        #expect(!transport.isStale)
        try web.parts.auth.setWeb(false)
        await #expect(throws: SealedClient.Failure.self) { try await transport.pull(PullRequest(since: 0)) }
        let op = Op(actor: .agent(agent: "muse", session: "default"), record: RecordRef(.todo, .v7()), kind: .create(["title": "x"]),
                    clock: HLC(millis: UInt64(Date().timeIntervalSince1970 * 1000), counter: 0, node: "a"))
        await #expect(throws: SealedClient.Failure.self) { try await transport.push(PushRequest(ops: [op])) }
        #expect(transport.isStale)
        #expect(try web.parts.store.record(op.record) == nil)
    }

    @Test func nothingIsReadAheadWhileOff() async throws {
        let web = try Web(), key = try web.key(), responder = try WebAgents(web.parts, web.config, logger: Logger(label: "test"))
        // Used lately, which is what would have it read.
        #expect(try web.parts.auth.caller(forToken: key, web: true) != nil)
        try web.parts.auth.setWeb(false)
        await responder.prepare()
        #expect(await responder.agents.kept.isEmpty, "nothing is read ahead for an address nobody can use")
        try web.parts.auth.setWeb(true)
        await responder.prepare()
        #expect(await responder.agents.kept == ["muse"])
    }

    @Test func offUntilItIsTurnedOn() async throws {
        let keys = try KeyRing(current: (id: 7, privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation))
        func parts(_ web: WebAgentsConfig?) throws -> ServerParts {
            try ServerParts(config: ServerConfig(keys: keys, devices: DeviceRegistry([.init(name: "mac", tokenSHA256: DeviceRegistry.hash(token: "token-for-mac"))]), host: "127.0.0.1", port: 0, webAgents: web))
        }
        #expect(try parts(WebAgentsConfig(port: 0, url: URL(string: "https://a.example/mcp"))).auth.webIsOn == false)
        // Without an address there's nothing to turn on, which Settings hears as "not set up".
        let none = try parts(nil)
        try await buildApplication(none).test(.live) { client in
            let mac = SealedClient(baseURL: URL(string: "http://localhost:\(try #require(client.port))")!, keyConfig: keys.config, token: "token-for-mac")
            #expect(try await mac.devices().agentWeb == nil)
            await #expect(throws: SealedClient.Failure.self) { try await mac.setAgentWeb(true) }
            #expect(!none.auth.webIsOn)
            try await mac.setAgentWeb(false)
        }
        // Set up, turned on, taken away and set up again: off, as the first time.
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = folder.appending(path: "b.sqlite").path
        #expect(try Web(path: path).parts.auth.webIsOn)
        _ = try ServerParts(config: ServerConfig(keys: keys, devices: DeviceRegistry([]), databasePath: path, host: "127.0.0.1", port: 0))
        #expect(try AuthStore(db: ServerStore(path: path).db).webIsOn == false)
    }
}

extension ServerStore {
    func usageOrNil(of agent: String) -> AgentUsage? { try? usage(of: agent) }
}
