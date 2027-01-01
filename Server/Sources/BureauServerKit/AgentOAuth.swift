import BureauAgent
import BureauWire
import Foundation
import HTTPTypes
import Hummingbird
import Logging
import NIOCore
import Synchronization

/// Signing in at the address for agents on the web, for apps that can't be given a key, such as Claude's connectors: the
/// part of OAuth 2.1 that MCP asks for. The server is its own authorization server.
///
///     GET  /.well-known/oauth-protected-resource[/mcp]   where to sign in (RFC 9728)
///     GET  /.well-known/oauth-authorization-server       how (RFC 8414)
///     POST /register                                     an app says what it is (RFC 7591)
///     GET  /authorize, POST /authorize                   the page that asks me for a code from Settings
///     POST /token                                        tokens, for the app
///
/// Strangers can reach all of it, so nothing is kept until a code of mine is used: what `/register` hands out holds what
/// the app said about itself, and is no secret. Anyone may register, so being registered proves nothing.
struct AgentOAuth: Sendable {
    typealias Answer = (reply: MCPHTTP.Reply, agent: String?, headers: HTTPFields)

    static let maxBody = 16 << 10, bodyTimeout = Duration.seconds(5)
    /// Bodies read at once. There are 256 connections, and strangers holding these open mustn't keep agents from the rest.
    static let maxReading = 64
    private let reading = Reading()
    private final class Reading: Sendable { let count = Mutex(0) }
    private let auth: AuthStore, logger: Logger
    /// `https://example.com`, who gives the tokens out, and `https://example.com/mcp`, what they're for. There may be two
    /// addresses, and each speaks only of itself, or an app would think it had been led astray.
    private let issuers: [String]
    private var issuer: String
    private var resource: String { issuer + "/mcp" }
    /// By address: requests to each path, and codes tried.
    private let requests: RateLimiter, tries: RateLimiter
    private let collect: @Sendable (RequestBody, Int) async throws -> Data
    /// Told of each access token, by its hash, before the app has it.
    private let gave: @Sendable (String) -> Void

    init(auth: AuthStore, issuers: [String], config: WebAgentsConfig, logger: Logger, gave: @escaping @Sendable (String) -> Void,
         collect: @escaping @Sendable (RequestBody, Int) async throws -> Data) {
        (self.auth, self.logger, self.gave, self.collect) = (auth, logger, gave, collect)
        (self.issuers, issuer) = (issuers, issuers[0])
        (requests, tries) = (RateLimiter(config.signInRequests), RateLimiter(config.signInTries))
    }

    /// As the address that was asked.
    func at(_ host: String?) -> AgentOAuth {
        var me = self
        if let asked = host.flatMap({ URL(string: "https://\($0)") }).map(Self.origin), issuers.contains(asked) { me.issuer = asked }
        return me
    }

    static func origin(_ url: URL) -> String { "https://\(url.host ?? "")\(url.port.map { $0 == 443 ? "" : ":\($0)" } ?? "")".lowercased() }

    /// What a 401 says, so an app knows where to go.
    func challenge(tokenRefused: Bool) -> String {
        "Bearer " + (tokenRefused ? #"error="invalid_token", "# : "") + #"resource_metadata="\#(issuer)/.well-known/oauth-protected-resource/mcp""#
    }

    /// nil: that's no path of mine.
    func answer(_ request: Request, from visitor: String) async -> Answer? {
        let routes: [String: (methods: [HTTPRequest.Method], answer: (Request) async throws -> Answer)] = [
            "/.well-known/oauth-protected-resource": ([.get], { _ in protectedResource }),
            "/.well-known/oauth-protected-resource/mcp": ([.get], { _ in protectedResource }),
            "/.well-known/oauth-authorization-server": ([.get], { _ in authorizationServer }),
            "/register": ([.post], register),
            "/authorize": ([.get, .post], { try await authorize($0, from: visitor) }),
            "/token": ([.post], token),
        ]
        guard let route = routes[request.uri.path] else { return nil }
        guard route.methods.contains(request.method) else {
            return (.init(status: 405), nil, [.allow: route.methods.map(\.rawValue).joined(separator: ", ")])
        }
        // Each path apart: Claude's servers ask for everyone who uses it, and someone else's setting up mustn't keep mine from its tokens.
        if case .limited(let after) = requests.take("\(request.uri.path) \(visitor)") { return Self.slowDown(after) }
        do { return try await route.answer(request) } catch let refusal as Refusal {
            return Self.json(400, ["error": refusal.error, "error_description": refusal.help])
        } catch is WebAgents.TimedOut { return (.init(status: 408), nil, [:]) } catch is NIOTooManyBytesError {
            return (.init(status: 413), nil, [:])
        } catch is Busy { return Self.slowDown(5) } catch {
            logger.error("web agent sign-in failed", metadata: ["error": "\(type(of: error))"])
            return (.init(status: 503), nil, [.retryAfter: "30"])
        }
    }

    private struct Refusal: Error {
        var error: String, help: String
        init(_ error: String, _ help: String) { (self.error, self.help) = (error, help) }
    }

    /// The small body of a request from anyone at all.
    private func body(_ request: Request) async throws -> Data {
        if let length = request.headers[.contentLength].flatMap({ Int($0) }), length > Self.maxBody { throw NIOTooManyBytesError(maxBytes: Self.maxBody) }
        guard reading.count.withLock({ n in
            guard n < Self.maxReading else { return false }
            n += 1
            return true
        }) else { throw Busy() }
        defer { reading.count.withLock { $0 -= 1 } }
        do { return try await collect(request.body, Self.maxBody) } catch let error where !(error is WebAgents.TimedOut || error is NIOTooManyBytesError) {
            // They went away in the middle of it, which is nothing wrong here.
            throw Refusal("invalid_request", "The body didn't arrive whole.")
        }
    }

    private struct Busy: Error {}

    // MARK: Where and how

    private var protectedResource: Answer {
        Self.json(200, Resource(resource: resource, authorization_servers: [issuer], bearer_methods_supported: ["header"], resource_name: "Bureau"))
    }

    private struct Resource: Encodable { var resource: String, authorization_servers: [String], bearer_methods_supported: [String], resource_name: String }

    private var authorizationServer: Answer {
        Self.json(200, Server(issuer: issuer, authorization_endpoint: issuer + "/authorize", token_endpoint: issuer + "/token", registration_endpoint: issuer + "/register",
                              response_types_supported: ["code"], response_modes_supported: ["query"], grant_types_supported: Self.grants,
                              token_endpoint_auth_methods_supported: ["none"], code_challenge_methods_supported: ["S256"], authorization_response_iss_parameter_supported: true))
    }

    private struct Server: Encodable {
        var issuer: String, authorization_endpoint: String, token_endpoint: String, registration_endpoint: String
        var response_types_supported: [String], response_modes_supported: [String], grant_types_supported: [String]
        var token_endpoint_auth_methods_supported: [String], code_challenge_methods_supported: [String], authorization_response_iss_parameter_supported: Bool
    }

    private static let grants = ["authorization_code", "refresh_token"]

    // MARK: Registering

    /// What an app said about itself, which is also its `client_id`.
    struct Client: Codable, Equatable {
        var name: String, redirects: [String]
        private enum CodingKeys: String, CodingKey { case name = "n", redirects = "r" }

        init(name: String, redirects: [String]) { (self.name, self.redirects) = (name, redirects) }

        init?(id: String) {
            guard id.utf8.count <= 8192, let data = Data(base64URL: id), let client = try? JSONDecoder().decode(Self.self, from: data), client.isValid else { return nil }
            self = client
        }

        var id: String {
            let e = JSONEncoder()
            e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            return ((try? e.encode(self)) ?? Data()).base64URL
        }

        /// The one I'm to be sent back to, if it's one of these. An app on my own computer may listen on another port each time (RFC 8252).
        func redirect(_ asked: String?) -> Redirect? {
            guard let asked else { return redirects.count == 1 ? Redirect(redirects[0]) : nil }
            guard let to = Redirect(asked) else { return nil }
            return redirects.contains { $0 == asked || (to.isLocal && Redirect($0)?.withoutPort == to.withoutPort) } ? to : nil
        }

        var isValid: Bool { (1...10).contains(redirects.count) && redirects.allSatisfy { Redirect($0) != nil } && name == Self.clean(name) && !name.isEmpty }

        /// It's shown on the page and in Settings.
        static func clean(_ name: String) -> String {
            String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .control && $0.properties.generalCategory != .format }).prefix(60))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    /// Somewhere a browser may be sent with a code: a site, or an app listening on the same computer.
    struct Redirect: Equatable {
        var text: String, host: String, isLocal: Bool, withoutPort: String

        init?(_ text: String) {
            guard text.utf8.count <= 512, text.utf8.allSatisfy({ (0x21...0x7E).contains($0) && !#""<>\^`{|}"#.utf8.contains($0) }),
                  var parts = URLComponents(string: text),
                  // As it's sent, since `host` turns xn--… into letters that can pass for another site's.
                  let host = parts.encodedHost?.lowercased(), !host.isEmpty, !host.contains("%"),
                  parts.user == nil, parts.password == nil, parts.fragment == nil else { return nil }
            isLocal = parts.scheme == "http" && ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host)
            guard isLocal || parts.scheme == "https" else { return nil }
            (self.text, self.host) = (text, host)
            parts.port = nil
            withoutPort = parts.string ?? text
        }

        /// With these added to what it asks for already.
        func adding(_ items: [(String, String)]) -> String {
            text + (text.contains("?") ? "&" : "?") + items.map { "\($0.0)=\(Form.encode($0.1))" }.joined(separator: "&")
        }
    }

    private struct Registration: Decodable { var client_name: String?, redirect_uris: [String]? }
    private struct Registered: Encodable {
        var client_id: String, client_id_issued_at: Int, client_name: String, redirect_uris: [String]
        var token_endpoint_auth_method = "none", grant_types = AgentOAuth.grants, response_types = ["code"]
    }

    private func register(_ request: Request) async throws -> Answer {
        let body = try await body(request)
        guard let asked = try? JSONDecoder().decode(Registration.self, from: body) else { throw Refusal("invalid_client_metadata", "That isn't an app's registration.") }
        let redirects = asked.redirect_uris ?? []
        guard (1...10).contains(redirects.count), redirects.allSatisfy({ Redirect($0) != nil }) else {
            throw Refusal("invalid_redirect_uri", "Give 1 to 10 redirect_uris, each https, or http on localhost.")
        }
        let name = Client.clean(asked.client_name ?? "")
        let client = Client(name: name.isEmpty ? "An app" : name, redirects: redirects)
        // Longer than it would be taken back.
        guard Client(id: client.id) == client else { throw Refusal("invalid_client_metadata", "Those redirect_uris are too long.") }
        return Self.json(201, Registered(client_id: client.id, client_id_issued_at: Int(Date().timeIntervalSince1970), client_name: client.name, redirect_uris: redirects))
    }

    // MARK: Asking me

    /// What the app asks for, in the page's address.
    private struct Ask { var id: String, client: Client, redirect: Redirect, challenge: String, state: String? }

    /// Nothing wrong is reported by sending the browser on, as anyone can register anywhere: it's said on the page.
    private func ask(_ query: String?) throws -> Ask {
        guard let form = Form(query ?? "") else { throw Refusal("invalid_request", "That address isn't complete.") }
        guard let id = form["client_id"], let client = Client(id: id) else { throw Refusal("invalid_client", "This server doesn't know the app. Remove Bureau from it and add it again.") }
        guard let redirect = client.redirect(form["redirect_uri"]) else { throw Refusal("invalid_request", "The app didn't register the address it wants you sent back to.") }
        guard form["response_type"] == "code" else { throw Refusal("unsupported_response_type", "The app asked for something other than a code.") }
        guard form["code_challenge_method"] == "S256", let challenge = form["code_challenge"], Data(base64URL: challenge)?.count == 32 else {
            throw Refusal("invalid_request", "The app has to use PKCE with S256.")
        }
        try check(form)
        guard form["state"]?.utf8.count ?? 0 <= 4096 else { throw Refusal("invalid_request", "The app's state is too long.") }
        return Ask(id: id, client: client, redirect: redirect, challenge: challenge, state: form["state"])
    }

    /// Tokens are for this address and no other (RFC 8707).
    private func check(_ form: Form) throws {
        func plain(_ s: String) -> String { (s.hasSuffix("/") ? String(s.dropLast()) : s).lowercased() }
        if let asked = form["resource"], ![resource, issuer].map(plain).contains(plain(asked)) { throw Refusal("invalid_target", "This server only gives access to \(resource).") }
    }

    private func authorize(_ request: Request, from visitor: String) async throws -> Answer {
        let ask: Ask
        do { ask = try self.ask(request.uri.query) } catch let refusal as Refusal { return Self.page(400, SignInPage.problem(refusal.help)) }
        func form(_ status: Int, _ problem: String? = nil) -> Answer {
            Self.page(status, SignInPage.form(app: ask.client.name, host: ask.redirect.host, isLocal: ask.redirect.isLocal, query: request.uri.query ?? "", problem: problem))
        }
        guard request.method == .post else { return form(200) }
        // Another site's page can't send this one.
        if let origin = request.headers[.origin], origin.lowercased() != issuer { return (.init(status: 403), nil, [:]) }
        if case .limited(let after) = tries.take(visitor) {
            var answer = form(429, "Too many tries. Wait \(after) seconds, then try again.")
            answer.headers[.retryAfter] = String(after)
            return answer
        }
        let body = try await body(request), auth = self.auth
        let code = Form(String(decoding: body, as: UTF8.self))?["code"] ?? ""
        guard let given = try await blocking({ try auth.authorize(code: code, client: ask.id, app: ask.client.name, host: ask.redirect.host,
                                                                  redirect: ask.redirect.text, challenge: ask.challenge) }) else {
            return form(400, "That code isn’t right, or it’s no longer valid. Make a new one in Bureau.")
        }
        logger.notice("web agents: an app was signed in", metadata: ["agent": "\(given.agent)"])
        let items = [("code", given.code)] + (ask.state.map { [("state", $0)] } ?? []) + [("iss", issuer)]
        return (.init(status: 303), given.agent, [.location: ask.redirect.adding(items)])
    }

    // MARK: Tokens

    private struct Tokens: Encodable { var access_token: String, refresh_token: String, token_type = "Bearer", expires_in = Int(AuthStore.accessLifetime) }

    private func token(_ request: Request) async throws -> Answer {
        let body = try await body(request), auth = self.auth
        guard let form = Form(String(decoding: body, as: UTF8.self)) else { throw Refusal("invalid_request", "The body has to be a form, with each value once.") }
        guard let client = form["client_id"], Client(id: client) != nil else { throw Refusal("invalid_client", "Register first, and send the client_id.") }
        try check(form)
        let tokens: AuthStore.AppTokens?
        switch form["grant_type"] {
        case "authorization_code":
            guard let code = form["code"], let verifier = form["code_verifier"], (43...128).contains(verifier.utf8.count) else {
                throw Refusal("invalid_request", "Send the code, and the code_verifier of 43 to 128 characters.")
            }
            guard let redirect = form["redirect_uri"] ?? Client(id: client)?.redirect(nil)?.text else { throw Refusal("invalid_request", "Send the redirect_uri.") }
            tokens = try await blocking { try auth.exchange(authorization: code, client: client, redirect: redirect, verifier: verifier) }
        case "refresh_token":
            guard let refresh = form["refresh_token"] else { throw Refusal("invalid_request", "Send the refresh_token.") }
            tokens = try await blocking { try auth.refresh(refresh, client: client) }
        default: throw Refusal("unsupported_grant_type", "This server knows authorization_code and refresh_token.")
        }
        guard let tokens else { throw Refusal("invalid_grant", "That isn't valid any more. Sign in again.") }
        gave(AuthStore.hash(tokens.access))
        return Self.json(200, Tokens(access_token: tokens.access, refresh_token: tokens.refresh))
    }

    // MARK: Answers

    private static func json(_ status: Int, _ value: some Encodable) -> Answer {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (.init(status: status, body: (try? e.encode(value)).map { String(decoding: $0, as: UTF8.self) }), nil, [:])
    }

    private static func slowDown(_ after: Int) -> Answer {
        var answer = json(429, ["error": "slow_down", "error_description": "Too many requests. Try again in \(after) seconds."])
        answer.headers[.retryAfter] = String(after)
        return answer
    }

    /// Nothing runs in it, nothing is fetched for it, and no other page can show it inside itself.
    private static func page(_ status: Int, _ html: String) -> Answer {
        (.init(status: status, body: html), nil, [
            .contentType: "text/html; charset=utf-8", .contentSecurityPolicy: "default-src 'none'; style-src 'unsafe-inline'; base-uri 'none'; frame-ancestors 'none'",
            HTTPField.Name("X-Frame-Options")!: "DENY", HTTPField.Name("Referrer-Policy")!: "same-origin", .xContentTypeOptions: "nosniff",
        ])
    }

    /// `application/x-www-form-urlencoded`, as queries and forms are. nil when it's broken or has a name twice, which OAuth forbids.
    struct Form {
        private var values: [String: String] = [:]
        subscript(_ name: String) -> String? { values[name] }

        init?(_ text: String) {
            for pair in text.split(separator: "&") {
                let halves = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding }
                guard let name = halves[0], let value = halves.count > 1 ? halves[1] : "", values.updateValue(value, forKey: name) == nil else { return nil }
            }
            // Sent empty is as good as not sent.
            values = values.filter { !$0.value.isEmpty }
        }

        static func encode(_ text: String) -> String {
            text.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")) ?? ""
        }
    }
}

/// The page an app opens for me. It works without scripts, and everything in it that isn't mine is escaped.
enum SignInPage {
    static func form(app: String, host: String, isLocal: Bool, query: String, problem: String?) -> String {
        page("""
        <h1>Connect \(escape(app)) to Bureau</h1>
        <p>\(isLocal ? "It’s an app on this computer." : "You’ll go back to <strong>\(escape(host))</strong>.") Only go on if you started this yourself.</p>
        <form method="post" action="/authorize?\(escape(query))">
        <label for="code">Sign-in code</label>
        <input id="code" name="code" required autofocus autocomplete="one-time-code" autocapitalize="characters" autocorrect="off" spellcheck="false" maxlength="24" placeholder="ABCD-EFGH-JKMN"\(problem == nil ? "" : " aria-invalid=\"true\" aria-describedby=\"problem\"")>
        \(problem.map { "<p id=\"problem\" role=\"alert\">\(escape($0))</p>" } ?? "")
        <button>Connect</button>
        </form>
        <p class="help">In Bureau, open Settings, then Agents, choose the agent this is for, and make a sign-in code. What you allow that agent is what the app may do.</p>
        """)
    }

    static func problem(_ text: String) -> String { page("<h1>This can’t be connected</h1>\n<p>\(escape(text))</p>") }

    static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;").replacingOccurrences(of: "'", with: "&#39;")
    }

    private static func page(_ body: String) -> String {
        """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Connect to Bureau</title>
        <style>
        :root { color-scheme: light dark; --ink: light-dark(#1d1d1f, #f5f5f7); --quiet: light-dark(#5f5f64, #a6a6ab); --line: light-dark(#c7c7cc, #48484a); --blue: light-dark(#0066cc, #2f86ea); --red: light-dark(#c4221b, #ff7b72); }
        body { margin: 0; font: 17px/1.45 -apple-system, system-ui, sans-serif; color: var(--ink); background: Canvas; }
        main { max-width: 26rem; margin: 0 auto; padding: 14vh 1.5rem 3rem; }
        h1 { font-size: 1.65rem; line-height: 1.2; margin: 0 0 .6rem; overflow-wrap: anywhere; }
        p { margin: 0 0 1.5rem; overflow-wrap: anywhere; }
        label { display: block; font-weight: 600; margin-bottom: .4rem; }
        input, button { box-sizing: border-box; width: 100%; font: inherit; border-radius: 10px; padding: .7rem .85rem; }
        input { border: 1px solid var(--line); background: Field; color: FieldText; font-size: 1.2rem; letter-spacing: .06em; font-variant-numeric: tabular-nums; }
        input[aria-invalid] { border-color: var(--red); }
        button { margin: 1rem 0 1.75rem; border: 0; background: var(--blue); color: #fff; font-weight: 600; cursor: pointer; }
        input:focus-visible, button:focus-visible { outline: 3px solid var(--blue); outline-offset: 2px; }
        #problem { color: var(--red); margin: .5rem 0 0; }
        .help { color: var(--quiet); font-size: .94rem; }
        </style>
        </head>
        <body><main>
        \(body)
        </main></body>
        </html>
        """
    }
}
