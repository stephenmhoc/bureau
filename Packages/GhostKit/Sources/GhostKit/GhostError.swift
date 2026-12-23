import Foundation

public enum GhostError: Error, Equatable, Sendable {
    /// The key or token isn't in `id:secret` form.
    case invalidKey
    /// The site URL couldn't be parsed.
    case invalidURL
    /// The site couldn't be reached (offline, DNS, Tailscale not connected, TLS failure).
    case unreachable(String)
    /// The connection dropped after the request may have reached the server.
    case outcomeUnknown(String)
    /// 401: the token is wrong or revoked.
    case unauthorized(String)
    /// 403: the token is good, but not for this.
    case forbidden(String)
    case notFound
    /// 409: the post changed on the server since we last saw it.
    case conflict(String)
    /// 422 and other 4xx validation problems.
    case rejected(String)
    case server(status: Int, message: String)
    /// The response wasn't what the Admin API returns (wrong URL, proxy page, etc.).
    case unexpectedResponse(String)

    /// The site certainly didn't do what was asked, so it needn't be looked for there.
    public var isRefusal: Bool {
        switch self {
        case .unreachable, .unauthorized, .forbidden, .notFound, .conflict, .rejected: true
        case .server(let status, _): status == 429
        default: false
        }
    }

    /// Worth retrying later without the user changing anything.
    public var isTransient: Bool {
        switch self {
        case .unreachable, .outcomeUnknown: true
        case .server(let status, _): status >= 500 || status == 429
        default: false
        }
    }
}

extension GhostError {
    /// What an answer that isn't a success says about whether the site did what was asked, when it isn't clear that it didn't: it
    /// or something in front of it gave up waiting, or went on to another page. Nil for an answer that is clear.
    static func unclear(status: Int, method: String) -> GhostError? {
        switch status {
        // 408, and what servers and proxies have made up for the same: 444, 460, 499.
        case 408, 425, 430, 432..<451, 452..<500: .outcomeUnknown("\(status)")
        // "See the page I made". Asking again at once would do no good, so this one stops.
        case 300..<400 where method != "GET" && ![301, 307, 308].contains(status): .unexpectedResponse("\(status)")
        default: nil
        }
    }

    static let longest = 200

    /// A site's own words, short enough to show and to keep.
    static func capped(_ message: String) -> String {
        let line = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > longest ? line.prefix(longest) + "…" : line
    }
}

extension GhostError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidKey:
            "That doesn't look like a Ghost key. It should look like 6ae4…:3f2b… (an ID, a colon, then a long hex secret)."
        case .invalidURL:
            "That site address isn't valid."
        case .unreachable(let detail):
            "Couldn't reach the site. If it's on your tailnet, check that Tailscale is connected. (\(detail))"
        case .unauthorized(let message):
            "The site rejected the key: \(message)"
        case .forbidden(let message):
            "The site doesn't allow that with this key: \(message)"
        case .outcomeUnknown(let detail):
            "The connection dropped before the site answered. (\(detail))"
        case .notFound:
            "Not found on the site. Check the address."
        case .conflict(let message):
            "The post was changed on the site since it was last synced. \(message)"
        case .rejected(let message):
            "The site refused the request: \(message)"
        case .server(let status, let message):
            "The site returned an error (\(status)): \(message)"
        case .unexpectedResponse(let detail):
            "The site didn't respond like a Ghost Admin API. \(detail)"
        }
    }
}
