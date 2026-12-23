import Foundation
import os
@testable import BureauPublish

/// A Ghost site and a Micro.blog account in this process. Every request of a session made here ends up here, whatever its
/// address, so no test can reach a real site.
final class FakeSites: @unchecked Sendable {
    enum Fault {
        /// The request never gets there.
        case unreachable
        /// The site does what was asked, and the answer is lost on the way back.
        case lostReply
        case status(Int, String? = nil)
        /// The site does what was asked, and something in front of it answers this instead.
        case lostStatus(Int)
    }

    struct Request: Sendable {
        var method: String
        var url: URL
        var body: Data
        var headers: [String: String] = [:]
        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
        var isMake: Bool { method == "POST" && !(json["action"] is String) && !isUpload }
        var isUpload: Bool { method == "POST" && (url.path.contains("images/upload") || url.path.hasSuffix("/media")) }
        var query: [String: String] {
            Dictionary((URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { a, _ in a }
        }
    }

    private let lock = NSRecursiveLock()
    private var ghost: [[String: Any]] = []
    private var blog: [[String: Any]] = []
    private var log: [Request] = []
    private var taken: [Request] = []
    private var faults: [(match: (Request) -> Bool, fault: Fault)] = []
    private var clock = 0
    private var drops = false, lost = false

    private let passingThrough: Bool
    let session: URLSession
    private static let registry = OSAllocatedUnfairLock<[String: FakeSites]>(initialState: [:])

    /// - Parameter passingThrough: sends requests on to a real site on this machine, and only the faults are made up.
    init(passingThrough: Bool = false) {
        self.passingThrough = passingThrough
        let config = URLSessionConfiguration.ephemeral, id = UUID().uuidString
        config.protocolClasses = [FakeProtocol.self]
        config.httpAdditionalHeaders = ["X-Fake": id]
        session = URLSession(configuration: config)
        Self.registry.withLockUnchecked { $0[id] = self }
    }

    static func find(_ id: String?) -> FakeSites? { id.flatMap { id in registry.withLockUnchecked { $0[id] } } }

    static let ghostSite = PublishSite(kind: .ghost, name: "My Site", address: URL(string: "https://blog.example.com")!, key: "6ae4057d55c8400001a47b58:" + String(repeating: "ab", count: 32))
    static let microSite = PublishSite(kind: .microblog, name: "My Blog", address: URL(string: "https://example.micro.blog/")!, key: "token")

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var ghostPosts: [[String: Any]] { locked { ghost } }
    var blogPosts: [[String: Any]] { locked { blog } }
    var requests: [Request] { locked { log } }
    /// The images that got there.
    var uploads: [Request] { locked { taken } }
    /// The next request that matches goes wrong this way.
    func failNext(_ fault: Fault, _ match: @escaping (Request) -> Bool = { _ in true }) { locked { faults.append((match, fault)) } }

    func editGhost(_ i: Int, _ change: (inout [String: Any]) -> Void) { locked { change(&ghost[i]); ghost[i]["updated_at"] = stamp() } }
    func editBlog(_ i: Int, content: String) { locked { blog[i]["content"] = [content] } }
    func setBlogStatus(_ i: Int, _ status: String) { locked { blog[i]["post-status"] = [status] } }
    func moveBlog(_ i: Int, to url: String) { locked { blog[i]["url"] = [url] } }
    /// The site takes the footer and doesn't keep it.
    var dropsFooters: Bool { get { locked { drops } } set { locked { drops = newValue } } }
    /// Every request is answered "not found", as when a site has moved.
    var isLost: Bool { get { locked { lost } } set { locked { lost = newValue } } }
    func deleteAll() { locked { ghost = []; blog = [] } }

    private func stamp() -> String {
        clock += 1
        return Date().addingTimeInterval(Double(clock)).ISO8601Format(.init(includingFractionalSeconds: true))
    }

    enum Answer { case reply(Int, Data, [String: String]), failure(URLError.Code) }

    func answer(_ r: Request) -> Answer {
        locked {
            log.append(r)
            if lost { return .reply(404, Data("<html>Not here</html>".utf8), [:]) }
            var fault: Fault?
            if let i = faults.firstIndex(where: { $0.match(r) }) { fault = faults.remove(at: i).fault }
            switch fault {
            case .unreachable: return .failure(.notConnectedToInternet)
            case .status(let code, let body): return .reply(code, Data((body ?? #"{"errors":[{"message":"No."}]}"#).utf8), [:])
            case .lostReply: _ = passingThrough ? pass(r) : handle(r); return .failure(.networkConnectionLost)
            case .lostStatus(let code): _ = passingThrough ? pass(r) : handle(r); return .reply(code, Data(), [:])
            case nil: return passingThrough ? pass(r) : handle(r)
            }
        }
    }

    private func pass(_ r: Request) -> Answer {
        guard r.url.host() == "localhost" else { return .failure(.cannotFindHost) }
        var request = URLRequest(url: r.url)
        (request.httpMethod, request.allHTTPHeaderFields) = (r.method, r.headers)
        if !r.body.isEmpty { request.httpBody = r.body }
        let done = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var answer = Answer.failure(.unknown)
        URLSession.shared.dataTask(with: request) { data, response, _ in
            if let http = response as? HTTPURLResponse { answer = .reply(http.statusCode, data ?? Data(), [:]) }
            done.signal()
        }.resume()
        done.wait()
        return answer
    }

    private func handle(_ r: Request) -> Answer { r.url.host() == "micro.blog" ? micropub(r) : admin(r) }

    private func reply(_ object: Any, _ code: Int = 200, _ headers: [String: String] = [:]) -> Answer {
        .reply(code, try! JSONSerialization.data(withJSONObject: object), headers)
    }

    private func admin(_ r: Request) -> Answer {
        let path = r.url.path().replacingOccurrences(of: "/ghost/api/admin/", with: "").split(separator: "/").map(String.init)
        let sent = (r.json["posts"] as? [[String: Any]])?.first ?? [:]
        switch (r.method, path.first, path.count) {
        case ("GET", "site", _): return reply(["site": ["title": "My Site", "url": "https://blog.example.com"]])
        case ("GET", "posts", 1): 
            if let id = r.query["filter"].flatMap({ $0.wholeMatch(of: /id:'(.*)'/) })?.output.1 { return reply(["posts": ghost.filter { $0["id"] as? String == String(id) }]) }
            return reply(["posts": Array(ghost.reversed())])
        case ("POST", "posts", 1):
            var p = sent
            p["id"] = "g\(ghost.count + 1)"
            if p["slug"] == nil { p["slug"] = "post-\(ghost.count + 1)" }
            p["url"] = "https://blog.example.com/\(p["slug"]!)/"
            p["created_at"] = Date().ISO8601Format()
            p["updated_at"] = stamp()
            if drops { p["codeinjection_foot"] = nil }
            ghost.append(p)
            return reply(["posts": [p]], 201)
        case (_, "posts", 2):
            guard let i = ghost.firstIndex(where: { $0["id"] as? String == path[1] }) else { return reply(["errors": [["message": "Post not found."]]], 404) }
            if r.method == "PUT" {
                guard sent["updated_at"] as? String == ghost[i]["updated_at"] as? String else { return reply(["errors": [["message": "Someone else is editing this post."]]], 409) }
                ghost[i].merge(sent) { $1 }
                ghost[i]["updated_at"] = stamp()
            }
            return reply(["posts": [ghost[i]]])
        case ("POST", "images", _):
            taken.append(r)
            return reply(["images": [["url": "https://blog.example.com/content/images/\(uploads.count).png"]]], 201)
        default: return reply([:], 404)
        }
    }

    private func micropub(_ r: Request) -> Answer {
        if r.isUpload { taken.append(r); return .reply(202, Data(), ["Location": "https://example.micro.blog/uploads/\(uploads.count).png"]) }
        func item(_ p: [String: Any]) -> [String: Any] { ["properties": p] }
        func at(_ url: String?) -> Int? { blog.firstIndex { ($0["url"] as? [String])?.first == url } }
        let missing = reply(["error_description": "Post not found."], 400)
        if r.method == "GET" {
            switch (r.query["q"], r.query["url"]) {
            case ("config", _): return reply(["destination": [["uid": "https://example.micro.blog/", "name": "example.micro.blog", "microblog-title": "My Blog"]]])
            case ("source", let url?): return at(url).map { reply(item(blog[$0])) } ?? missing
            case ("source", nil): return reply(["items": blog.reversed().map(item)])
            default: return reply([:], 404)
            }
        }
        if r.json["action"] as? String == "update" {
            guard let i = at(r.json["url"] as? String) else { return missing }
            blog[i].merge(r.json["replace"] as? [String: Any] ?? [:]) { $1 }
            return .reply(200, Data(), ["Location": r.json["url"] as! String])
        }
        var p = r.json["properties"] as? [String: Any] ?? [:]
        let url = "https://example.micro.blog/\(blog.count + 1).html"
        p["url"] = [url]
        blog.append(p)
        return .reply(202, Data(), ["Location": url])
    }
}

final class FakeProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while case let n = stream.read(&buffer, maxLength: buffer.count), n > 0 { body.append(contentsOf: buffer[..<n]) }
            stream.close()
        }
        guard let sites = FakeSites.find(request.value(forHTTPHeaderField: "X-Fake")) else { client?.urlProtocol(self, didFailWithError: URLError(.badURL)); return }
        switch sites.answer(.init(method: request.httpMethod ?? "GET", url: request.url!, body: body, headers: request.allHTTPHeaderFields ?? [:])) {
        case .failure(let code): client?.urlProtocol(self, didFailWithError: URLError(code))
        case .reply(let code, let data, let headers):
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }
    }
}

/// Sites kept in memory.
final class FakeKeeper: SiteKeeping, @unchecked Sendable {
    private let sites: OSAllocatedUnfairLock<[PublishSite]>
    var isLocked = false
    init(_ sites: [PublishSite]) { self.sites = .init(initialState: sites) }
    func load() throws -> SiteList { if isLocked { throw CocoaError(.fileReadNoPermission) }; return SiteList(sites.withLock { $0 }) }
    func removeAll() throws { try save([]) }
    func save(_ new: [PublishSite]) throws { sites.withLock { $0 = new } }
}
