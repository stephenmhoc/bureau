import AsyncHTTPClient
import BureauClient
import BureauCore
import BureauEngine
@testable import BureauServerKit
import Crypto
import Foundation
import GRDB
import HTTPTypes
import Hummingbird
import HummingbirdHTTP2
import HummingbirdTesting
import Logging
import NIOPosix
import NIOSSL
import Synchronization
import Testing
import X509

/// Stands in for Apple's push service: HTTP/2 over TLS, checking what Apple checks.
final class StandInAPNs: Sendable {
    struct Got: Sendable {
        var token: String, headers: HTTPFields, body: Data, version: Bool
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var aps: [String: Any] { json["aps"] as? [String: Any] ?? [:] }
        func header(_ name: String) -> String? { headers[HTTPField.Name(name)!] }
        var isAlert: Bool { header("apns-push-type") == "alert" }
    }

    static let config = APNsConfig(key: .init(), keyID: "ABC123DEFG", teamID: "DEF123GHIJ", topic: "com.example.app")
    private let state = Mutex<(got: [Got], answers: [(Int, String)])>(([], []))
    var got: [Got] { state.withLock { $0.got } }
    var alerts: [Got] { got.filter(\.isAlert) }
    /// Answers the next requests with these, then with 200.
    func answer(_ answers: (Int, String)...) { state.withLock { $0.answers = answers } }

    func run(_ body: @Sendable @escaping (APNsSender) async throws -> Void) async throws {
        let key = P256.Signing.PrivateKey(), name = try DistinguishedName { CommonName("localhost") }
        let certificate = try Certificate(version: .v3, serialNumber: .init(), publicKey: .init(key.publicKey), notValidBefore: .now - 3600, notValidAfter: .now + 3600,
                                          issuer: name, subject: name, signatureAlgorithm: .ecdsaWithSHA256,
                                          extensions: try .init { SubjectAlternativeNames([.dnsName("localhost")]) }, issuerPrivateKey: .init(key))
        let nio = try NIOSSLCertificate(bytes: Array(certificate.serializeAsPEM().pemString.utf8), format: .pem)
        let tls = TLSConfiguration.makeServerConfiguration(certificateChain: [.certificate(nio)], privateKey: .privateKey(try .init(bytes: Array(key.pemRepresentation.utf8), format: .pem)))
        let router = Router()
        router.post("/3/device/:token") { request, context in
            let data = Data(buffer: try await request.body.collect(upTo: 8192))
            let (status, reason) = self.take(Got(token: try context.parameters.require("token"), headers: request.headers, body: data, version: request.head.authority != nil))
            return Response(status: .init(code: status), body: status == 200 ? .init() : .init(byteBuffer: ByteBuffer(string: reason)))
        }
        let app = Application(router: router, server: try .http2Upgrade(tlsConfiguration: tls), configuration: .init(address: .hostname("localhost", port: 0)))
        var client = APNsSender.configuration()
        // As on Linux: Apple's own TLS wants more of a certificate than this one has.
        client.tlsConfiguration = .makeClientConfiguration()
        client.tlsConfiguration?.trustRoots = .certificates([nio])
        let configuration = client
        try await app.test(.live) { test in
            let host = "https://localhost:\(try #require(test.port))"
            let sender = APNsSender(Self.config, hosts: [.production: host, .sandbox: host], client: HTTPClient(eventLoopGroup: .singletonMultiThreadedEventLoopGroup, configuration: configuration))
            do { try await body(sender) } catch { await sender.shutdown(); throw error }
            await sender.shutdown()
        }
    }

    private func take(_ got: Got) -> (Int, String) {
        func refuse(_ status: Int, _ reason: String) -> (Int, String) { (status, #"{"reason":"\#(reason)"}"#) }
        let bearer = got.header("authorization")?.split(separator: " ").last.map(String.init) ?? ""
        let parts = bearer.split(separator: ".").map { Data(base64URL: String($0)) }
        guard parts.count == 3, let head = parts[0], let claims = parts[1], let raw = parts[2],
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw),
              try! Self.config.key().publicKey.isValidSignature(signature, for: Data(bearer.split(separator: ".").prefix(2).joined(separator: ".").utf8)),
              let h = try? JSONSerialization.jsonObject(with: head) as? [String: String], h == ["alg": "ES256", "kid": Self.config.keyID],
              let c = try? JSONSerialization.jsonObject(with: claims) as? [String: Any], c["iss"] as? String == Self.config.teamID,
              let made = c["iat"] as? Int, abs(Date().timeIntervalSince1970 - Double(made)) < 3600
        else { return refuse(403, "InvalidProviderToken") }
        // Only HTTP/2 has an authority of its own, and Apple speaks nothing else.
        guard got.version, got.header("apns-topic") == Self.config.topic, got.body.count <= 4096, (got.header("apns-collapse-id") ?? "").utf8.count <= 64 else { return refuse(400, "BadTopic") }
        return state.withLock {
            $0.got.append(got)
            guard !$0.answers.isEmpty else { return (200, "") }
            let (status, reason) = $0.answers.removeFirst()
            return status == 200 ? (200, "") : refuse(status, reason)
        }
    }
}

private extension Data {
    init?(base64URL text: String) {
        let s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: s + String(repeating: "=", count: (4 - s.count % 4) % 4))
    }
}

@Suite struct NoticeTests {
    let h: Harness
    let phone: UUID
    static let token = String(repeating: "ab", count: 32)
    static let agent = "claude-code"

    init() throws {
        h = try Harness()
        phone = try #require(try h.parts.auth.list(caller: UUID()).devices.first { $0.name == "phone" }?.id)
    }

    private var store: ServerStore { h.parts.store }
    /// The devices that take pushes.
    private func devices() throws -> [String] { try store.db.read { try String.fetchAll($0, sql: "SELECT device FROM push_device") } }
    private func hasStarted() throws -> Bool { try store.db.read { try Int.fetchOne($0, sql: "SELECT seq FROM push_cursor") != nil } }

    private func notices(_ sender: APNsSender?) throws -> Notices { try Notices(store: store, sender: sender, logger: Logger(label: "test")) }

    private func register(_ token: String? = token, alerts: Bool = true, device: UUID? = nil, now: Date = Date()) throws {
        try store.db.write { try PushDevices.register(.init(token: token, environment: .production, alerts: alerts), device: device ?? phone, now: now, $0) }
    }

    private func policy(_ scope: Scope = .all) -> Principal {
        .agent(AgentPolicy(name: Self.agent, permissions: may("read.todos", "create.todos", "update.todos.own", "delete.todos.own", "ask", "complete.todos.own"), scope: scope), session: "s")
    }

    private func clock(_ now: Date) -> HLC { HLC(millis: UInt64(now.timeIntervalSince1970 * 1000), counter: 0, node: "test") }

    private func mine(_ kind: Op.Kind, _ todo: UUID, by device: String = "mac", now: Date = Date()) throws {
        let op = Op(actor: .user(device: device), record: RecordRef(.todo, todo), kind: kind, clock: clock(now))
        #expect(try store.push([op], as: .device(name: device, scope: .all), now: now)[op.id]?.seq != nil)
    }

    private func theirs(_ kind: Op.Kind, _ todo: UUID, now: Date = Date()) throws {
        let op = Op(actor: .agent(agent: Self.agent, session: "s"), record: RecordRef(.todo, todo), kind: kind, clock: clock(now))
        let result = try store.push([op], as: policy(), now: now)[op.id]
        #expect(result?.seq != nil, "\(String(describing: result))")
    }

    private func given(_ title: String = "Plan the secret party", now: Date = Date()) throws -> UUID {
        let id = UUID.v7()
        try mine(.create(["title": .string(title), "state": "open", "assignee": .string(Self.agent)]), id, now: now)
        return id
    }

    @Test func aQuestionReachesThePhoneWithoutAWordOfIt() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender)
            try register()
            let old = try given(), t = Date() - 60
            try theirs(.set(["question": "From before", "needsYou": true]), old, now: t)
            try await n.read()   // the first start: nothing older is news
            let id = try given(now: t + 1)
            try theirs(.set(["question": "May or June?", "needsYou": true]), id, now: t + 2)
            try await n.read()
            _ = try await n.deliver()

            let push = try #require(apple.alerts.first)
            #expect(apple.alerts.count == 1 && push.token == Self.token)
            #expect(push.header("apns-priority") == "10" && push.header("apns-collapse-id") == NoticeKey.identifier(id))
            #expect(Int(push.header("apns-expiration") ?? "").map { $0 > Int(Date().timeIntervalSince1970) } == true)
            #expect(UUID(uuidString: push.header("apns-id") ?? "") != nil)
            #expect(push.json["todo"] as? String == id.uuidString && push.aps["mutable-content"] as? Int == 1 && push.aps["interruption-level"] as? String == "active")
            let all = apple.got.map { String(decoding: $0.body, as: UTF8.self) + $0.headers.map(\.description).joined() }.joined()
            #expect(!all.contains("June") && !all.contains("party") && !all.contains("claude"))
            // Said once.
            try await n.read()
            _ = try await n.deliver()
            #expect(apple.alerts.count == 1)
        }
    }

    @Test func finishingIsQuietAndTakesTheQuestionsPlace() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), t = Date() - 60
            try register()
            try await n.read()
            let id = try given(now: t), own = UUID.v7()
            try theirs(.create(["title": "Its own", "state": "open"]), own, now: t)
            try theirs(.set(["state": "completed"]), id, now: t + 1)
            try theirs(.set(["state": "completed"]), own, now: t + 1)
            try await n.read()
            _ = try await n.deliver()
            #expect(apple.alerts.count == 1, "only what I gave it")
            let push = try #require(apple.alerts.first)
            #expect(push.aps["interruption-level"] as? String == "passive" && push.aps["sound"] == nil && push.json["done"] as? Int == 1)
            #expect(push.header("apns-priority") == "5" && push.header("apns-collapse-id") == NoticeKey.identifier(id))
            // The Logbook needs to know when, and who.
            let f = try #require(try store.record(RecordRef(.todo, id))?.fields)
            #expect(f["completedBy"]?.string?.hasPrefix("agent/claude-code") == true && f["completedAt"]?.string != nil)
        }
    }

    /// What was committed as the server stopped is sent by the next one, and what was sent isn't sent again.
    @Test func aRestartNeitherMissesNorRepeats() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let t = Date() - 60
            try register()
            try await notices(sender).read()
            let a = try given(now: t), b = try given(now: t)
            try theirs(.set(["question": "One?", "needsYou": true]), a, now: t + 1)
            let second = try notices(sender)
            try await second.read()   // decided, and stopped before sending
            try theirs(.set(["question": "Two?", "needsYou": true]), b, now: t + 2)
            for _ in 0..<2 {
                let again = try notices(sender)
                try await again.read()
                _ = try await again.deliver()
            }
            #expect(Set(apple.alerts.compactMap { $0.json["todo"] as? String }) == [a.uuidString, b.uuidString] && apple.alerts.count == 2)
        }
    }

    @Test func onlyDevicesThatCanSeeItAreTold() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), t = Date() - 60
            let work = UUID.v7()
            _ = try h.parts.auth.newDeviceToken(name: "work", scope: Scope(areas: [work]))
            let other = try #require(try h.parts.auth.list(caller: UUID()).devices.first { $0.name == "work" }?.id)
            try register(device: other)
            try await n.read()
            let id = try given(now: t)
            try theirs(.set(["question": "Private?", "needsYou": true]), id, now: t + 1)
            try await n.read()
            _ = try await n.deliver()
            #expect(apple.got.isEmpty)
            #expect(try store.noticeTodo(id, in: Scope(areas: [work])) == nil && store.noticeTodo(id, in: .all) != nil)
        }
    }

    @Test func aLapsedTokenGoesAndALateOneTriesAgain() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), t = Date() - 60
            try register()
            try await n.read()
            let id = try given(now: t)
            try theirs(.set(["question": "May?", "needsYou": true]), id, now: t + 1)
            try await n.read()
            apple.answer((429, "TooManyRequests"))
            #expect(try await n.deliver() == 60)
            #expect(try await n.deliver() > 50, "not before its time")
            #expect(apple.alerts.count == 1)
            _ = try await n.deliver(now: Date() + 61)
            #expect(apple.alerts.count == 2)
            for (i, reason) in [(410, "Unregistered"), (400, "BadDeviceToken")].enumerated() {
                try register()
                try theirs(.set(["question": .string(reason.1)]), id, now: t + 2 + Double(i))
                try await n.read()
                apple.answer(reason)
                _ = try await n.deliver(now: Date() + 3600)
                #expect(try devices().isEmpty)
            }
        }
    }

    /// Nothing is lost while the key is wrong, and Apple isn't asked over and over.
    @Test func aWrongKeyHoldsEverythingForAWhile() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), t = Date() - 60
            try register()
            try await n.read()
            try theirs(.set(["question": "May?", "needsYou": true]), try given(now: t), now: t + 1)
            try await n.read()
            apple.answer((403, "InvalidProviderToken"))
            _ = try await n.deliver()
            _ = try await n.deliver()
            #expect(apple.got.count == 1)
            _ = try await notices(sender).deliver()
            #expect(apple.alerts.count == 2, "started again with the right one")
        }
    }

    @Test func answeredBeforeItWentItStays() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), t = Date() - 60
            try register()
            try await n.read()
            let id = try given(now: t)
            try theirs(.set(["question": "May?", "needsYou": true]), id, now: t + 1)
            try await n.read()
            try mine(.set(["reply": "June", "needsYou": false]), id, now: t + 2)
            _ = try await n.deliver()
            #expect(apple.alerts.isEmpty)
        }
    }

    /// iOS lets only the app take a notification off the screen, so a silent push wakes it, whenever the last one was.
    @Test func hintsAreRareExceptToClearTheScreen() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), start = Date()
            var hints: Int { apple.got.count { !$0.isAlert } }
            try register()
            try await n.read()
            let id = try given()
            try await n.read()
            _ = try await n.deliver()
            #expect(hints == 1)
            let hint = try #require(apple.got.last)
            #expect(hint.header("apns-push-type") == "background" && hint.header("apns-priority") == "5" && hint.header("apns-expiration") == "0")
            #expect(Set(hint.aps.keys) == ["content-available"] && hint.json.count == 1)

            _ = try given("Another")
            try await n.read()
            _ = try await n.deliver(now: start + 60)
            #expect(hints == 1, "one in fifteen minutes")
            _ = try await n.deliver(now: start + 16 * 60)
            #expect(hints == 2)

            try theirs(.set(["question": "May?", "needsYou": true]), id, now: Date())
            try await n.read()
            _ = try await n.deliver(now: start + 17 * 60)
            #expect(apple.alerts.count == 1 && hints == 2)
            try mine(.set(["reply": "June", "needsYou": false]), id, now: Date() + 1)
            try await n.read()
            _ = try await n.deliver(now: start + 18 * 60)
            #expect(hints == 3, "answered on the Mac")
        }
    }

    @Test func aDeviceThatIsHereOrMadeTheChangeGetsNoHint() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender)
            try register()
            try await n.read()
            try mine(.create(["title": "x", "state": "open"]), .v7(), by: "phone")
            try await n.read()
            _ = try await n.deliver()
            #expect(apple.got.isEmpty)
            _ = try given()
            try await n.read()
            await n.presence.whileWaiting(phone) { _ = try? await n.deliver() }
            #expect(apple.got.isEmpty)
            _ = try await n.deliver()
            #expect(apple.got.isEmpty, "its wait has only just ended")
            n.presence.pulls(phone)
            _ = try await n.deliver()
            #expect(apple.got.isEmpty)
        }
    }

    @Test func aRevokedOrReplacedDeviceIsForgotten() throws {
        let auth = h.parts.auth
        try register()
        _ = try auth.newDeviceToken(name: "phone")
        #expect(try devices().isEmpty)
        try register()
        // The same phone under another name.
        _ = try auth.newDeviceToken(name: "phone-2")
        let second = try #require(try auth.list(caller: UUID()).devices.first { $0.name == "phone-2" }?.id)
        try register(device: second)
        #expect(try devices() == [second.uuidString])
        try auth.revoke(device: second, by: nil)
        #expect(try devices().isEmpty)
        try register()
        try register(nil)
        #expect(try devices().isEmpty)
    }

    @Test func theRoutesAreForDevicesAndTheirOwn() async throws {
        let id = try given()
        let key = try h.parts.auth.createAgentKey(CreateAgentKeyRequest(name: Self.agent, permissions: may("read.todos"), scope: .all)).key
        try await h.run { url in
            let client = h.client(url, device: "phone")
            let answer = try await client.setNoticeToken(.init(token: Self.token, environment: .sandbox, alerts: true)), todo = try await client.noticeTodo(id)
            #expect(!answer.sends && todo.fields["title"] == "Plan the secret party")
            await #expect(throws: SealedClient.Failure.server(status: 404, error: "not found")) { try await client.noticeTodo(UUID()) }
            await #expect(throws: SealedClient.Failure.server(status: 400, error: "bad token")) { try await client.setNoticeToken(.init(token: "../x", environment: .sandbox, alerts: true)) }
            let agent = h.client(url, device: "", token: key)
            await #expect(throws: SealedClient.Failure.server(status: 403, error: "only for a device")) { try await agent.setNoticeToken(.init(token: Self.token, environment: .sandbox, alerts: true)) }
        }
        #expect(try devices() == [phone.uuidString])
    }

    /// From an agent's push to Apple, by the running loop.
    @Test func itsSentWithinSeconds() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            try register()
            let id = try given(), n = try notices(sender), running = Task { await n.run(h.parts.notifier) }
            while try !hasStarted() { try await Task.sleep(for: .milliseconds(10)) }
            let started = ContinuousClock.now
            try theirs(.set(["question": "May?", "needsYou": true]), id, now: Date())
            await h.parts.notifier.advance(to: try store.currentSeq())
            while apple.alerts.isEmpty, .now - started < .seconds(10) { try await Task.sleep(for: .milliseconds(10)) }
            #expect(apple.alerts.count == 1 && .now - started < .seconds(3))
            running.cancel()
            await running.value
        }
    }

    @Test func aNewQuestionAfterMyAnswerIsntHeldBack() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), now = Date()
            try register()
            try await n.read()
            let id = try given()
            try theirs(.set(["question": "May?", "needsYou": true]), id)
            try await n.read()
            _ = try await n.deliver()
            #expect(apple.alerts.count == 1)
            // Both before it looks again.
            try mine(.set(["reply": "June", "needsYou": false]), id, now: Date() + 1)
            try theirs(.set(["question": "Which week?", "needsYou": true, "reply": .null]), id, now: Date() + 2)
            try await n.read(now: now + 3)
            _ = try await n.deliver(now: now + 3)
            #expect(apple.alerts.count == 2)
        }
    }

    @Test func aHintThatWasRefusedGoesLater() async throws {
        let apple = StandInAPNs()
        try await apple.run { sender in
            let n = try notices(sender), now = Date()
            try register()
            try await n.read()
            _ = try given()
            try await n.read()
            apple.answer((403, "InvalidProviderToken"))
            _ = try await n.deliver(now: now)
            _ = try await n.deliver(now: now + 60)
            #expect(apple.got.count == 1)
            _ = try await n.deliver(now: now + 31 * 60)
            #expect(apple.got.count == 2, "nothing is lost while the key is wrong")
        }
    }

    /// The address for agents in the cloud is another way in, with the same server behind it.
    @Test func aQuestionFromTheWebIsSentToo() async throws {
        let web = try WebAgentTests.Web(), key = try web.key("muse", may("read.todos", "create.todos", "update.todos.own", "delete.todos.own", "ask", "complete.todos.own")), todo = try web.todo("Find a dentist")
        try web.change(.set(["assignee": "muse"]), todo)
        let mac = try #require(try web.parts.auth.list(caller: UUID()).devices.first { $0.name == "mac" }?.id), apple = StandInAPNs()
        try await apple.run { sender in
            try await web.parts.store.db.write { try PushDevices.register(.init(token: Self.token, environment: .production, alerts: true), device: mac, now: Date(), $0) }
            let n = try Notices(store: web.parts.store, sender: sender, logger: Logger(label: "test")), running = Task { await n.run(web.parts.notifier) }
            while try await web.parts.store.db.read({ try Int.fetchOne($0, sql: "SELECT seq FROM push_cursor") }) == nil { try await Task.sleep(for: .milliseconds(10)) }
            try await web.run { c in
                let started = ContinuousClock.now
                let asked = try await c.call("ask", ["id": .ref(todo.id), "question": "Monday or Tuesday?"], key: key)
                #expect(!asked.failed, "\(asked.text)")
                while apple.alerts.isEmpty, .now - started < .seconds(20) { try await Task.sleep(for: .milliseconds(10)) }
                // It looks by itself every minute, so this was the question waking it.
                #expect(.now - started < .seconds(20))
            }
            let push = try #require(apple.alerts.first)
            #expect(apple.alerts.count == 1 && push.header("apns-collapse-id") == NoticeKey.identifier(todo.id) && !"\(push.json)".contains("Monday"))
            running.cancel()
            await running.value
        }
    }

    @Test func settingsAreAllOrNothing() throws {
        #expect(try APNsConfig.fromEnvironment([:]) == nil && APNsConfig.fromEnvironment(["BUREAU_APNS_KEY_FILE": ""]) == nil)
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try Data(P256.Signing.PrivateKey().pemRepresentation.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var env = ["BUREAU_APNS_KEY_FILE": file.path, "BUREAU_APNS_KEY_ID": "ABC123DEFG", "BUREAU_APNS_TEAM_ID": "DEF123GHIJ", "BUREAU_APNS_TOPIC": "com.example.app"]
        #expect(try APNsConfig.fromEnvironment(env)?.topic == "com.example.app")
        env["BUREAU_APNS_TEAM_ID"] = nil
        #expect(throws: ConfigError.self) { try APNsConfig.fromEnvironment(env) }
    }
}
