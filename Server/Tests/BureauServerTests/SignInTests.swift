import BureauCore
@testable import BureauServerKit
import BureauWire
import Foundation
import GRDB
import Testing
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Apps that sign in (OAuth) at the address for agents on the web, over real HTTP and as Claude does it.
@Suite struct SignInTests {
    typealias Web = WebAgentTests.Web
    typealias Answer = WebAgentTests.Answer
    static let callback = "https://claude.ai/api/mcp/auth_callback", verifier = String(repeating: "v", count: 50)
    static let access: (permissions: [Permission], scope: Scope) = (may("read.todos", "create.todos"), .all)

    /// Sees redirects instead of following them: they lead to someone else's site.
    final class Still: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) { completionHandler(nil) }
    }

    struct App: Sendable {
        let client: WebAgentTests.Client
        private let session = URLSession(configuration: .ephemeral, delegate: Still(), delegateQueue: nil)
        init(_ client: WebAgentTests.Client) { self.client = client }

        func send(_ method: String, _ path: String, _ body: String? = nil, type: String = "application/x-www-form-urlencoded", headers: [String: String] = [:]) async throws -> Answer {
            var r = URLRequest(url: URL(string: "http://localhost:\(client.port)\(path)")!)
            (r.httpMethod, r.httpBody) = (method, body.map { Data($0.utf8) })
            if body != nil { r.setValue(type, forHTTPHeaderField: "Content-Type") }
            for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
            let (data, response) = try await session.data(for: r)
            var out: [String: String] = [:]
            for (k, v) in (response as! HTTPURLResponse).allHeaderFields { out["\(k)".lowercased()] = "\(v)" }
            return Answer(status: (response as! HTTPURLResponse).statusCode, headers: out, body: data)
        }

        static func form(_ values: [String: String?]) -> String { values.compactMap { k, v in v.map { "\(k)=\(AgentOAuth.Form.encode($0))" } }.joined(separator: "&") }

        func register(_ redirects: [String] = [callback], name: String = "Claude") async throws -> Answer {
            let list = redirects.map { "\"\($0)\"" }.joined(separator: ",")
            return try await send("POST", "/register", #"{"client_name":"\#(name)","redirect_uris":[\#(list)],"token_endpoint_auth_method":"client_secret_post"}"#, type: "application/json")
        }

        func page(_ id: String, _ change: [String: String?] = [:]) -> String {
            var q: [String: String?] = ["response_type": "code", "client_id": id, "redirect_uri": callback, "code_challenge": AuthStore.challenge(for: verifier),
                                        "code_challenge_method": "S256", "state": "a b&c=/+", "resource": "https://agents.example.com/mcp", "scope": "x"]
            q.merge(change) { $1 }
            return "/authorize?" + Self.form(q)
        }

        func token(_ values: [String: String?]) async throws -> Answer { try await send("POST", "/token", Self.form(values)) }

        /// The code the browser brings back, once I've typed mine.
        func approve(_ id: String, with code: String) async throws -> String {
            let back = try await send("POST", page(id), Self.form(["code": code]))
            #expect(back.status == 303)
            let parts = try #require(URLComponents(string: back.headers["location"] ?? ""))
            #expect(parts.host == "claude.ai" && parts.path == "/api/mcp/auth_callback")
            let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
            #expect(items["state"] == "a b&c=/+" && items["iss"] == "https://agents.example.com")
            return try #require(items["code"])
        }

        func exchange(_ id: String, _ code: String, _ change: [String: String?] = [:]) async throws -> Answer {
            try await token(["grant_type": "authorization_code", "code": code, "client_id": id, "redirect_uri": callback, "code_verifier": verifier].merging(change) { $1 })
        }

        func refresh(_ id: String, _ token: String) async throws -> Answer { try await self.token(["grant_type": "refresh_token", "refresh_token": token, "client_id": id]) }

        /// All of it: an app signed in as `agent`.
        func signIn(_ web: Web, as agent: String = "claude") async throws -> (id: String, access: String, refresh: String) {
            let id = try #require(try await register().json["client_id"]?.string)
            let tokens = try await exchange(id, approve(id, with: SignInTests.code(web, agent)))
            #expect(tokens.status == 200 && tokens.json["token_type"] == "Bearer" && tokens.json["expires_in"] == 3600)
            return (id, try #require(tokens.json["access_token"]?.string), try #require(tokens.json["refresh_token"]?.string))
        }
    }

    static func code(_ web: Web, _ agent: String = "claude") throws -> String {
        try web.parts.auth.signInCode(AgentSignInCodeRequest(name: agent, permissions: access.permissions, scope: access.scope)).code
    }

    @Test func anAppFindsItsWayFromTheRefusal() async throws {
        let web = try Web()
        try await web.run { c in
            let app = App(c), refused = try await c.call("today", key: nil)
            #expect(refused.headers["www-authenticate"] == #"Bearer resource_metadata="https://agents.example.com/.well-known/oauth-protected-resource/mcp""#)
            #expect(try await c.call("today", key: "bua_old").headers["www-authenticate"]?.hasPrefix(#"Bearer error="invalid_token", resource_metadata="#) == true)
            for path in ["/.well-known/oauth-protected-resource", "/.well-known/oauth-protected-resource/mcp"] {
                let r = try await app.send("GET", path)
                #expect(r.status == 200 && r.headers["content-type"] == "application/json")
                #expect(r.json["resource"] == "https://agents.example.com/mcp" && r.json["authorization_servers"] == .array(["https://agents.example.com"]))
            }
            let how = try await app.send("GET", "/.well-known/oauth-authorization-server")
            #expect(how.status == 200 && how.json["issuer"] == "https://agents.example.com")
            #expect(how.json["registration_endpoint"] == "https://agents.example.com/register" && how.json["code_challenge_methods_supported"] == .array(["S256"]))
            #expect(try await app.send("GET", "/token").status == 405)
            try web.parts.auth.setWeb(false)
            #expect(try await app.send("GET", "/.well-known/oauth-authorization-server").status == 503)
        }
    }

    @Test func signedInItIsTheAgent() async throws {
        let web = try Web(), key = try web.key("muse")
        try web.todo("Buy milk")
        try await web.run { c in
            let app = App(c), mine = try await app.signIn(web)
            #expect(try await c.call("list", ["list": "inbox"], key: mine.access).text.contains("Buy milk"))
            let tools = try await c.modern("tools/list", key: mine.access).tools
            #expect(tools.contains("today") && !tools.contains("write_journal"))

            let claude = try #require(try web.parts.auth.list(caller: UUID()).agents.first { $0.name == "claude" })
            #expect(claude.remote && claude.keys == 0 && claude.codeUntil == nil && claude.lastUsed != nil)
            #expect(claude.signIns.count == 1 && claude.signIns[0].app == "Claude" && claude.signIns[0].host == "claude.ai" && claude.signIns[0].lastUsed != nil)
            #expect(try web.parts.auth.workingAgents().keys.contains("claude"))
            #expect(try web.parts.auth.remotePolicies(usedSince: Date().addingTimeInterval(-60)).map(\.name) == ["claude"])

            // Only here: not where my devices are, and a refresh token opens nothing by itself.
            #expect(try web.parts.auth.caller(forToken: mine.access) == nil)
            #expect(try await c.call("today", key: mine.refresh).status == 401)

            try web.parts.auth.setPaused(agent: "claude", true)
            #expect(try await c.call("today", key: mine.access).text.contains("paused"))
            try web.parts.auth.setPaused(agent: "claude", false)

            // One signed out leaves the other, and its key, alone.
            let other = try await app.signIn(web)
            try web.parts.auth.revoke(signIn: claude.signIns[0].id, of: "claude")
            #expect(throws: AuthError.notFound) { try web.parts.auth.revoke(signIn: claude.signIns[0].id, of: "claude") }
            #expect(try await c.call("today", key: mine.access).status == 401)
            #expect(try await app.refresh(mine.id, mine.refresh).json["error"] == "invalid_grant")
            #expect(try await c.call("today", key: other.access).status == 200)
            try web.parts.auth.revoke(agent: "claude")
            #expect(try await c.call("today", key: other.access).status == 401)
            #expect(try await c.call("today", key: key).status == 200)
        }
    }

    @Test func aCodeOfMineWorksOnce() async throws {
        let web = try Web { $0.signInTries = .init(capacity: 100, perSecond: 1) }
        try await web.run { c in
            let app = App(c), id = try #require(try await app.register().json["client_id"]?.string)
            func attempt(_ code: String, headers: [String: String] = [:]) async throws -> Int { try await app.send("POST", app.page(id), App.form(["code": code]), headers: headers).status }
            let first = try Self.code(web), second = try Self.code(web)
            #expect(try web.parts.auth.list(caller: UUID()).agents[0].codeUntil != nil)
            for wrong in ["", "nonsense", first, "ABCD-EFGH-JKMN", String(repeating: "A", count: 9000)] { #expect(try await attempt(wrong) == 400, "\(wrong.prefix(20))") }
            #expect(try await attempt(second, headers: ["Origin": "https://evil.example"]) == 403)
            #expect(try await attempt(String(repeating: "A", count: 20_000)) == 413)
            // However I type it.
            #expect(try await attempt(SetupCode.display(second).lowercased(), headers: ["Origin": "https://agents.example.com"]) == 303)
            #expect(try await attempt(second) == 400)
            // Nor one for a device, one that's late, or one whose agent is gone.
            #expect(try await attempt(web.parts.auth.invite(by: UUID()).code) == 400)
            let request = AgentSignInCodeRequest(name: "claude", permissions: Self.access.permissions, scope: Self.access.scope)
            #expect(try await attempt(web.parts.auth.signInCode(request, now: Date().addingTimeInterval(-601)).code) == 400)
            let last = try Self.code(web)
            try web.parts.auth.revoke(agent: "claude")
            #expect(try await attempt(last) == 400)
        }
        #expect(throws: AuthError.agentDiffers) {
            _ = try web.key("claude-code", remote: false)
            _ = try Self.code(web, "claude-code")
        }
    }

    @Test func thePageOnlySendsMeWhereTheAppSaid() async throws {
        let web = try Web()
        try await web.run { c in
            let app = App(c), id = try #require(try await app.register(name: "<b>Claude</b>\\u202e").json["client_id"]?.string)
            let page = try await app.send("GET", app.page(id)), html = String(decoding: page.body, as: UTF8.self)
            #expect(page.status == 200 && page.headers["content-type"] == "text/html; charset=utf-8" && page.headers["x-frame-options"] == "DENY")
            #expect(html.contains("&lt;b&gt;Claude&lt;/b&gt;") && !html.contains("<b>") && !html.contains("\u{202e}") && html.contains("claude.ai"))
            let wrong: [[String: String?]] = [["client_id": nil], ["client_id": "x"], ["redirect_uri": "https://evil.example/"], ["redirect_uri": Self.callback + "/x"], ["response_type": "token"],
                                              ["code_challenge": nil], ["code_challenge": String(repeating: "!", count: 43)], ["code_challenge_method": "plain"], ["code_challenge_method": nil], ["resource": "https://other.example/mcp"]]
            for change in wrong {
                let r = try await app.send("GET", app.page(id, change))
                #expect(r.status == 400 && r.headers["location"] == nil && !String(decoding: r.body, as: UTF8.self).contains("<form"), "\(change)")
            }
            #expect(try await app.send("GET", app.page(id) + "&state=again").status == 400)

            for bad in ["http://evil.example/", "javascript:alert(1)", "data:text/html,x", "https://a@evil.example/", "https://claude.ai/#x", "/relative", "https://claude.ai/ x", "https://%D1%81laude.ai/"] {
                let r = try await app.register([bad])
                #expect(r.status == 400 && r.json["error"] == "invalid_redirect_uri", "\(bad)")
            }
            #expect(try await app.register([]).status == 400)
            #expect(try await app.register(Array(repeating: "https://a.example/" + String(repeating: "x", count: 400), count: 10)).status == 201)
            // A name that would read as another site's is shown as it's sent.
            let lookalike = "https://xn--80ak6aa92e.com/cb", fake = try #require(try await app.register([lookalike]).json["client_id"]?.string)
            #expect(String(decoding: try await app.send("GET", app.page(fake, ["redirect_uri": lookalike])).body, as: UTF8.self).contains("<strong>xn--80ak6aa92e.com</strong>"))
            // One on my own computer listens where there's room.
            let local = try #require(try await app.register(["http://127.0.0.1:1000/callback"]).json["client_id"]?.string)
            #expect(try await app.send("GET", app.page(local, ["redirect_uri": "http://127.0.0.1:2000/callback"])).status == 200)
            #expect(try await app.send("GET", app.page(local, ["redirect_uri": "http://127.0.0.1:2000/other"])).status == 400)
        }
    }

    @Test func tokensAreForWhoeverAskedForThem() async throws {
        let web = try Web()
        try await web.run { c in
            let app = App(c), id = try #require(try await app.register().json["client_id"]?.string), other = try #require(try await app.register(name: "Other").json["client_id"]?.string)
            let code = try await app.approve(id, with: Self.code(web))
            let wrong: [[String: String?]] = [["code_verifier": String(repeating: "w", count: 50)], ["client_id": other], ["redirect_uri": "https://claude.ai/"], ["code": "x"]]
            for change in wrong { #expect(try await app.exchange(id, code, change).json["error"] == "invalid_grant", "\(change)") }
            #expect(try await app.exchange(id, code, ["code_verifier": nil]).json["error"] == "invalid_request")
            #expect(try await app.exchange(id, code, ["resource": "https://other.example"]).json["error"] == "invalid_target")
            #expect(try await app.exchange(id, code, ["grant_type": "password"]).json["error"] == "unsupported_grant_type")
            let tokens = try await app.exchange(id, code)
            #expect(tokens.status == 200 && tokens.headers["cache-control"] == "no-store")
            let access = try #require(tokens.json["access_token"]?.string)
            #expect(try await app.refresh(other, tokens.json["refresh_token"]?.string ?? "").json["error"] == "invalid_grant")
            #expect(try await c.call("today", key: access).status == 200)
            // The code again: someone else has it.
            #expect(try await app.exchange(id, code).status == 400)
            #expect(try await c.call("today", key: access).status == 401)
        }
    }

    @Test func refreshing() throws {
        let web = try Web(), auth = web.parts.auth, start = Date()
        func signIn(_ now: Date) throws -> AuthStore.AppTokens {
            let mine = try auth.signInCode(AgentSignInCodeRequest(name: "claude", permissions: Self.access.permissions, scope: Self.access.scope), now: now).code
            let code = try #require(try auth.authorize(code: mine, client: "c", app: "Claude", host: "claude.ai", redirect: "r", challenge: AuthStore.challenge(for: "v"), now: now)).code
            #expect(try auth.exchange(authorization: code, client: "c", redirect: "r", verifier: "v", now: now.addingTimeInterval(121)) == nil)
            return try #require(try auth.exchange(authorization: code, client: "c", redirect: "r", verifier: "v", now: now))
        }
        func works(_ t: String, _ now: Date) throws -> Bool { try auth.caller(forToken: t, web: true, now: now) != nil }
        let first = try signIn(start)
        #expect(try works(first.access, start.addingTimeInterval(3599)) && !works(first.access, start.addingTimeInterval(3601)))
        // For months, as long as it's used.
        var now = start, tokens = first
        for _ in 0..<5 {
            now += 80 * 86_400
            tokens = try #require(try auth.refresh(tokens.refresh, client: "c", now: now))
            #expect(try works(tokens.access, now))
        }
        // Asked twice at once, or again because the answer was lost: both go on.
        let twin = try #require(try auth.refresh(tokens.refresh, client: "c", now: now)), again = try #require(try auth.refresh(tokens.refresh, client: "c", now: now + 30))
        #expect(try works(twin.access, now) && works(again.access, now) && auth.refresh(twin.refresh, client: "c", now: now + 40) != nil)
        // Later than that, someone has a copy.
        #expect(try auth.refresh(tokens.refresh, client: "c", now: now + 61) == nil)
        #expect(try !works(again.access, now) && auth.refresh(again.refresh, client: "c", now: now + 62) == nil)
        // Taken and used at the same moment: whoever goes on second is found out, though neither token was used twice.
        let shared = try signIn(now), app = try #require(try auth.refresh(shared.refresh, client: "c", now: now)), thief = try #require(try auth.refresh(shared.refresh, client: "c", now: now + 10))
        let going = try #require(try auth.refresh(app.refresh, client: "c", now: now + 3500))
        #expect(try auth.refresh(thief.refresh, client: "c", now: now + 3600) == nil && !works(going.access, now + 3600))
        // Not used for a season, it's signed out, and nothing of it is left.
        let old = try signIn(now)
        now += 91 * 86_400
        #expect(try auth.refresh(old.refresh, client: "c", now: now) == nil)
        _ = try signIn(now)
        #expect(try auth.db.read { try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM agent_grant") } == 1)
    }

    @Test func strangersAreHeldUpByAddress() async throws {
        let web = try Web { $0.signInTries = .init(capacity: 2, perSecond: 0.01) }
        try await web.run { c in
            let app = App(c), id = try #require(try await app.register().json["client_id"]?.string), code = try Self.code(web)
            func attempt(_ code: String, from: String) async throws -> Answer { try await app.send("POST", app.page(id), App.form(["code": code]), headers: ["X-Forwarded-For": from]) }
            for expected in [400, 400, 429] { #expect(try await attempt("AAAA-AAAA-AAAA", from: "203.0.113.9").status == expected) }
            #expect(try await attempt(code, from: "198.51.100.7, 203.0.113.9").headers["retry-after"] != nil)
            // One customer has a whole /64.
            for (from, expected) in [("2001:db8:1:2::1", 400), ("2001:db8:1:2::2", 400), ("2001:db8:1:2:ffff::3", 429)] { #expect(try await attempt("AAAA-AAAA-AAAA", from: from).status == expected) }
            #expect(try await attempt(code, from: "198.51.100.7").status == 303)
        }
    }

    /// Two addresses lead here, and an app is told only of the one it asked.
    @Test func eachAddressSpeaksOfItself() async throws {
        let web = try Web { $0.alsoAt = URL(string: "https://old.example.net/mcp") }
        try await web.run { c in
            for (host, address) in [("agents.example.com", "agents.example.com"), ("OLD.example.net", "old.example.net"), ("old.example.net:443", "old.example.net"), ("evil.example", "agents.example.com")] {
                func ask(_ line: String) async throws -> String { try await WebAgentTests().raw(port: c.port, "\(line) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nContent-Length: 0\r\n\r\n") }
                let resource = try await ask("GET /.well-known/oauth-protected-resource/mcp").replacingOccurrences(of: "\\/", with: "/")
                #expect(resource.contains("\"https://\(address)/mcp\"") && resource.contains("[\"https://\(address)\"]"))
                #expect(try await ask("GET /.well-known/oauth-authorization-server").replacingOccurrences(of: "\\/", with: "/").contains("\"https://\(address)/token\""))
                #expect(try await ask("POST /mcp").contains("resource_metadata=\"https://\(address)/.well-known/"))
            }
        }
    }

    /// Through the tunnel it's Cloudflare that says who's asking, and nobody else is believed about that.
    @Test func cloudflareSaysWhoIsAskingOnlyThroughTheTunnel() async throws {
        for isTunnel in [true, false] {
            let web = try Web(proxies: isTunnel ? ["127.0.0.1", "::1"] : []) { $0.signInTries = .init(capacity: 1, perSecond: 0.01) }
            try await web.run { c in
                let app = App(c), id = try #require(try await app.register().json["client_id"]?.string)
                func attempt(_ cloudflare: String) async throws -> Int {
                    try await app.send("POST", app.page(id), App.form(["code": "AAAA-AAAA-AAAA"]), headers: ["CF-Connecting-IP": cloudflare, "X-Forwarded-For": "203.0.113.9"]).status
                }
                #expect(try await attempt("198.51.100.1") == 400)
                #expect(try await attempt("198.51.100.1") == 429)
                #expect(try await attempt("198.51.100.2") == (isTunnel ? 400 : 429))
            }
        }
    }

    /// Every hour an app has a token that nobody has seen before.
    @Test func strangersCantHoldUpANewToken() async throws {
        let web = try Web { $0.unknownKeys = .init(capacity: 2, perSecond: 0.01); $0.keysReadAgain = 600 }
        try await web.run { c in
            for _ in 0..<4 { _ = try await c.call("today", key: AuthStore.randomToken(prefix: "bua_")) }
            #expect(try await c.call("today", key: AuthStore.randomToken(prefix: "bua_")).status == 429)
            let app = App(c), mine = try await app.signIn(web)
            #expect(try await c.call("today", key: mine.access).status == 200)
            let next = try await app.refresh(mine.id, mine.refresh)
            #expect(next.status == 200)
            #expect(try await c.call("today", key: next.json["access_token"]?.string).status == 200)
        }
    }

    /// An app that writes its `client_id` another way than the server is the same app from start to finish.
    @Test func anIDIsTakenAsItsSent() async throws {
        let web = try Web()
        try await web.run { c in
            let app = App(c), id = Data(#"{"r":["\#(Self.callback)"], "n":"Claude"}"#.utf8).base64URL
            let code = try await app.approve(id, with: Self.code(web))
            #expect(try await app.exchange(id, code).status == 200)
        }
    }

    @Test func theAddressIsWrittenOneWay() throws {
        func url(_ text: String) throws -> String? { try WebAgentsConfig.fromEnvironment(["BUREAU_AGENTS_PORT": "81", "BUREAU_AGENTS_URL": text], sealedPort: 80)?.url?.absoluteString }
        #expect(try ["https://Example.com", "https://example.com:443/mcp", "https://example.com/mcp"].map(url) == Array(repeating: "https://example.com/mcp", count: 3))
        #expect(try url("https://example.com:8443/mcp") == "https://example.com:8443/mcp")
        #expect(throws: (any Error).self) { _ = try url("https://example.com/other") }
    }

    @Test func onlyMyDevicesMakeCodes() async throws {
        let web = try Web(), key = try web.key("muse")
        func ask(_ token: String, _ route: String, _ body: some Encodable) async throws -> BinaryHTTP.Response {
            await web.parts.inner.handle(BinaryHTTP.Request(method: "POST", authority: Wire.innerAuthority, path: route, headers: [
                (Wire.Header.authorization, "Bearer \(token)"), (Wire.Header.time, String(Int64(Date().timeIntervalSince1970 * 1000))),
                (Wire.Header.requestID, UUID().uuidString), (Wire.Header.protocolVersion, String(ProtocolVersion.current)),
            ], body: try JSONEncoder().encode(body)))
        }
        let request = AgentSignInCodeRequest(name: "claude", permissions: Self.access.permissions, scope: Self.access.scope)
        #expect(try await ask(key, Wire.Route.agentSignInCode, request).status == 403)
        let made = try await ask("token-for-mac", Wire.Route.agentSignInCode, request)
        let code = try JSONDecoder().decode(InviteResponse.self, from: made.body).code
        #expect(made.status == 200 && SetupCode.normalize(code) == code)
        #expect(try await ask("token-for-mac", Wire.Route.revokeSignIn, RevokeSignInRequest(name: "claude", signIn: UUID())).status == 404)
        let list = try JSONDecoder().decode(DeviceListResponse.self, from: try await ask("token-for-mac", Wire.Route.devices, DeviceListRequest()).body)
        #expect(list.agentFeatures == 3 && list.agents.first { $0.name == "claude" }?.codeUntil != nil)
    }
}
