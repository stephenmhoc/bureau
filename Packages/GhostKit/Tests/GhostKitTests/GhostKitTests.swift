import CryptoKit
import Foundation
import Testing
@testable import GhostKit

private let sampleKey = "6ae4057d55c8400001a47b58:" + String(repeating: "ab", count: 32)

@Suite struct CredentialsTests {
    @Test func parsesIdAndSecret() throws {
        let creds = try GhostCredentials(apiKey: "  \(sampleKey)\n")
        #expect(creds.id == "6ae4057d55c8400001a47b58")
        #expect(creds.apiKey == sampleKey)
    }

    @Test(arguments: ["", "nocolon", ":abcd", "id:nothex!!", "id:abcd", "a:b:c"])
    func rejectsMalformedKeys(_ key: String) {
        #expect(throws: GhostError.invalidKey) { try GhostCredentials(apiKey: key) }
    }

    @Test func tokenIsAValidHS256JWT() throws {
        let creds = try GhostCredentials(apiKey: sampleKey)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let parts = creds.token(now: now).split(separator: ".").map(String.init)
        #expect(parts.count == 3)

        let header = try JSONSerialization.jsonObject(with: base64URLDecode(parts[0])) as! [String: String]
        #expect(header == ["alg": "HS256", "typ": "JWT", "kid": creds.id])
        let payload = try JSONSerialization.jsonObject(with: base64URLDecode(parts[1])) as! [String: Any]
        #expect(payload["aud"] as? String == "/admin/")
        #expect(payload["iat"] as? Int == 1_800_000_000)
        #expect(payload["exp"] as? Int == 1_800_000_300)

        let key = SymmetricKey(data: Data(hex: String(repeating: "ab", count: 32))!)
        let expected = HMAC<SHA256>.authenticationCode(for: Data((parts[0] + "." + parts[1]).utf8), using: key)
        #expect(GhostCredentials.base64URL(Data(expected)) == parts[2])
    }

    private func base64URLDecode(_ s: String) -> Data {
        var b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b.count % 4 != 0 { b += "=" }
        return Data(base64Encoded: b)!
    }
}

@Suite struct URLNormalizationTests {
    @Test(arguments: [
        ("blog.example.com", "https://blog.example.com"),
        ("https://blog.example.com/", "https://blog.example.com"),
        ("https://blog.example.com/ghost/", "https://blog.example.com"),
        ("https://example.com/blog/ghost/#/dashboard", "https://example.com/blog"),
        ("http://localhost:2369", "http://localhost:2369"),
    ])
    func normalizes(_ input: String, _ expected: String) throws {
        #expect(try GhostClient.normalizeSiteURL(input).absoluteString == expected)
    }

    @Test(arguments: ["", "   ", "ftp://example.com", "https://"])
    func rejects(_ input: String) {
        #expect(throws: GhostError.invalidURL) { try GhostClient.normalizeSiteURL(input) }
    }
}

@Suite struct EntryBuilderTests {
    let date = Date(timeIntervalSince1970: 1_793_328_480) // 2026-10-30 02:48 UTC
    let ny = TimeZone(identifier: "America/New_York")!
    let enUS = Locale(identifier: "en_US")

    @Test func untitledEntryGetsDateTitleAndInternalTag() {
        let post = EntryBuilder.post(title: "  ", markdown: "Hello", tags: ["Life"], status: .published,
                                     date: date, locale: enUS, timeZone: ny)
        // Apple uses a narrow no-break space before AM/PM.
        #expect(post.title.replacingOccurrences(of: "\u{202F}", with: " ") == "Thursday, October 29, 2026 · 10:48 PM")
        #expect(post.tags == ["Life", "#untitled"])
        #expect(post.status == .published)
    }

    @Test func titledEntryKeepsTitleAndDropsUntitledTag() {
        let post = EntryBuilder.post(title: " A day ", markdown: "x", tags: ["#untitled", "life", "Life", " "],
                                     status: .draft, date: date, locale: enUS, timeZone: ny)
        #expect(post.title == "A day")
        #expect(post.tags == ["life"])
    }

    @Test func markdownBecomesHTML() {
        let html = EntryBuilder.html(fromMarkdown: "# Hi\n\nSome *em* and **strong**.\n\n- one\n- two\n\n> quote")
        #expect(html.contains("<h1>Hi</h1>"))
        #expect(html.contains("<em>em</em>"))
        #expect(html.contains("<strong>strong</strong>"))
        #expect(html.contains("<li>one</li>"))
        #expect(html.contains("<blockquote>"))
    }

    /// Not made curly or into longer dashes on the way.
    @Test func punctuationGoesOutAsItWasWritten() {
        #expect(EntryBuilder.html(fromMarkdown: #"He said "no" -- it's... fine"#) == "<p>He said &quot;no&quot; -- it's... fine</p>\n")
    }

    @Test func noticesHTMLButNotInCode() {
        let o = MarkdownOutline("a <b onclick='x()'>b</b>\n\n<script>\nrun()\n</script>\n\n`<i>`\n\n    <u>")
        #expect(o.html.count == 3 && o.html[0] == "<b onclick='x()'>" && o.html[2].hasPrefix("<script>"))
    }

    @Test func gfmExtrasAndRawHTML() {
        let html = EntryBuilder.html(fromMarkdown: "| a | b |\n|---|---|\n| 1 | 2 |\n\n~~gone~~ https://example.com\n\n<aside>kept</aside>")
        #expect(html.contains("<table>"))
        #expect(html.contains("<s>gone</s>"))
        #expect(html.contains("<a href=\"https://example.com\">"))
        #expect(html.contains("<aside>kept</aside>"))
    }

    @Test func errorMapping() {
        let body = Data(#"{"errors":[{"message":"Saving failed!","context":"Someone else is editing this post."}]}"#.utf8)
        #expect(GhostClient.error(status: 409, data: body) == .conflict("Saving failed! Someone else is editing this post."))
        #expect(GhostClient.error(status: 401, data: Data()) == .unauthorized("unauthorized"))
        #expect(GhostClient.error(status: 403, data: Data()) == .forbidden("forbidden"))
        #expect(GhostClient.error(status: 503, data: Data()).isTransient)
        #expect(!GhostClient.error(status: 422, data: Data()).isTransient)
        for error in [GhostClient.error, MicropubClient.error] as [(Int, Data, String) -> GhostError] {
            for status in [303, 408, 460, 499, 500, 504, 524] { #expect(!error(status, Data(), "POST").isRefusal, "\(status) may have done it") }
            for status in [301, 400, 401, 403, 404, 409, 413, 422, 429, 451] { #expect(error(status, Data(), "POST").isRefusal, "\(status)") }
        }
    }
}

/// Where keys and writing may go.
@Suite struct SafetyTests {
    /// Answers with a redirect to another host, and notes who was asked.
    private final class Redirecting: URLProtocol {
        nonisolated(unsafe) static var hosts: [String] = []
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func stopLoading() {}
        override func startLoading() {
            Self.hosts.append(request.url?.host() ?? "")
            var next = request
            next.url = URL(string: "https://elsewhere.example.com/")
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: nil, headerFields: ["Location": next.url!.absoluteString])!
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    @Test func redirectsAreRefused() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [Redirecting.self]
        let client = GhostClient(baseURL: URL(string: "https://blog.example.com")!, credentials: try GhostCredentials(apiKey: "a:" + String(repeating: "ab", count: 32)), session: GhostClient.session(config))
        await #expect(throws: GhostError.rejected("The site redirected to another address. Use the final address instead.")) { try await client.site() }
        #expect(Redirecting.hosts == ["blog.example.com"])
    }

    @Test func onlyEncryptedAddressesWithoutPasswords() throws {
        #expect(throws: GhostError.invalidURL) { try GhostClient.normalizeSiteURL("http://blog.example.com") }
        #expect(try GhostClient.normalizeSiteURL("https://me:secret@blog.example.com/").absoluteString == "https://blog.example.com")
        #expect(try GhostClient.normalizeSiteURL("http://localhost:2368").absoluteString == "http://localhost:2368")
    }

    @Test func descriptionsHoldNoKeys() throws {
        let secret = String(repeating: "ab", count: 32), credentials = try GhostCredentials(apiKey: "a:" + secret)
        let ghost = GhostClient(baseURL: URL(string: "https://blog.example.com")!, credentials: credentials), micro = MicropubClient(token: "my-token")
        var dumped = ""
        dump(credentials, to: &dumped); dump(ghost, to: &dumped); dump(micro, to: &dumped)
        for text in ["\(credentials)", "\(ghost)", "\(micro)", String(reflecting: ghost), String(reflecting: micro), dumped] {
            #expect(!text.contains(secret) && !text.contains("my-token") && !text.contains("32 bytes"))
        }
    }

    @Test func aMicroblogErrorSaysOnlyItsOwnDescription() {
        let page = Data("<html>\(String(repeating: "secret words ", count: 50))</html>".utf8)
        #expect(MicropubClient.error(status: 422, data: page) == .rejected("It gave no reason."))
        #expect(MicropubClient.error(status: 400, data: Data(#"{"error_description":"Post not found."}"#.utf8)) == .notFound)
        #expect(MicropubClient.error(status: 403, data: Data()) == .forbidden("It gave no reason."))
        guard case .rejected(let said) = MicropubClient.error(status: 422, data: Data(#"{"error_description":"\#(String(repeating: "a", count: 900))"}"#.utf8)) else { Issue.record("not rejected"); return }
        #expect(said.count == 201)
    }
}

/// Runs against the throwaway dev Ghost when GHOST_DEV_URL and GHOST_DEV_ADMIN_KEY are set
/// (see scripts/test-ghostkit.sh). Skipped otherwise.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["GHOST_DEV_ADMIN_KEY"] != nil))
struct LiveGhostTests {
    let client: GhostClient = {
        let env = ProcessInfo.processInfo.environment
        return GhostClient(baseURL: try! GhostClient.normalizeSiteURL(env["GHOST_DEV_URL"]!),
                           credentials: try! GhostCredentials(apiKey: env["GHOST_DEV_ADMIN_KEY"]!))
    }()

    @Test func siteInfo() async throws {
        let site = try await client.site()
        #expect(!site.title.isEmpty)
    }

    @Test func publishUntitledThenEditThenDetectConflict() async throws {
        let entry = EntryBuilder.post(title: "", markdown: "Live test **entry** \(UUID())", tags: ["bureau-test"],
                                      status: .published, date: .now)
        let created = try await client.createPost(entry)
        #expect(created.status == .published)
        #expect(created.title == entry.title)
        #expect(created.slug != "untitled")

        let fetched = try await client.post(id: created.id)
        #expect(fetched.tags?.map(\.name).contains("#untitled") == true)

        var edit = entry
        edit.title = "Now with a title"
        edit.tags = ["bureau-test"]
        let updated = try await client.updatePost(id: created.id, updatedAt: created.updatedAt, edit)
        #expect(updated.title == "Now with a title")

        // A changed edit sent with the stale timestamp must be refused, not overwrite.
        // (Ghost only checks when a field actually changes.)
        edit.title = "Stale edit"
        await #expect(throws: GhostError.self) {
            _ = try await client.updatePost(id: created.id, updatedAt: created.updatedAt, edit)
        }
    }

    @Test func draftStaysDraft() async throws {
        let post = try await client.createPost(
            EntryBuilder.post(title: "Draft test", markdown: "draft", tags: [], status: .draft, date: .now))
        #expect(post.status == .draft)
    }

    @Test func listsPostsAndTags() async throws {
        let posts = try await client.recentPosts(limit: 5)
        #expect(!posts.isEmpty)
        _ = try await client.tags()
    }

    @Test func uploadsImage() async throws {
        // 1x1 PNG
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!
        let url = try await client.uploadImage(png, filename: "pixel.png", mimeType: "image/png")
        #expect(url.absoluteString.contains("/content/images/"))
    }

    @Test func wrongKeyIsUnauthorized() async throws {
        let bad = GhostClient(baseURL: client.baseURL,
                              credentials: try GhostCredentials(apiKey: "6ae4057d55c8400001a47b58:" + String(repeating: "cd", count: 32)))
        await #expect {
            _ = try await bad.recentPosts()
        } throws: { error in
            if case GhostError.unauthorized = error { return true }
            return false
        }
    }
}

@Suite struct OutlineTests {
    @Test func findsWhatThePageWillHave() {
        let o = MarkdownOutline("See [their *site*](https://example.com) and ![a cat](bureau://attachment/x).\n\n`[code](no)`\n\n| a | b |\n|---|---|\n| 1 | 2 |\n")
        #expect(o.links == [.init(text: "their site", url: "https://example.com")])
        #expect(o.images == [.init(text: "a cat", url: "bureau://attachment/x")])
        #expect(o.tables == 1)
        #expect(o.brokenLinks.isEmpty)
    }

    @Test func noticesALinkThatNeverCloses() {
        #expect(MarkdownOutline("Read [this](https://example.com/a b) today").brokenLinks == ["this"])
        #expect(MarkdownOutline("An [aside] (in brackets), and `[code](a b)`").brokenLinks.isEmpty)
    }
}
