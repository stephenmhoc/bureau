import BureauWire
import Foundation
import HTTPTypes
import Hummingbird

/// The Mac app's update feed and disk images, served in the clear at `GET /mac/<file>` (docs/RELEASING.md).
///
/// These files are public by design and need no trust in the host: Sparkle checks each update's EdDSA signature,
/// and macOS checks the Developer ID signature and notarization. Only the feed and `Bureau*.dmg` are served, from one
/// flat directory, with no listings.
public struct Releases: Sendable {
    /// The directory `release-mac.sh publish` copies into, as seen by the server.
    public let directory: URL

    public init(directory: String) {
        self.directory = URL(fileURLWithPath: directory, isDirectory: true)
    }

    /// The content type for a file name the route will serve, or nil for every other name.
    public static func contentType(for name: String) -> String? {
        if name == "appcast.xml" { return "application/xml; charset=utf-8" }
        guard name.hasPrefix("Bureau"), name.hasSuffix(".dmg"), !name.contains("..") else { return nil }
        // "Bureau.dmg" (the latest) or "Bureau-<version>.dmg".
        let middle = name.dropFirst("Bureau".count).dropLast(".dmg".count)
        if middle.isEmpty { return "application/x-apple-diskimage" }
        guard middle.first == "-", middle.count > 1,
              middle.dropFirst().allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || ".+-_".contains($0)) })
        else { return nil }
        return "application/x-apple-diskimage"
    }

    /// The feed is checked for changes; versioned images never change; `Bureau.dmg` moves with each release.
    static func cacheControl(for name: String) -> String {
        switch name {
        case "appcast.xml", "Bureau.dmg": "no-cache"
        default: "public, max-age=31536000, immutable"
        }
    }

    /// A regular file (not a link or folder) that the route may serve, with its size.
    func file(named name: String) -> (path: String, size: Int)? {
        guard Self.contentType(for: name) != nil else { return nil }
        let path = directory.appendingPathComponent(name).path
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue
        else { return nil }
        return (path, size)
    }

    func headers(for name: String, size: Int) -> HTTPFields {
        [.contentType: Self.contentType(for: name)!, .contentLength: String(size), .cacheControl: Self.cacheControl(for: name),
         HTTPField.Name("X-Content-Type-Options")!: "nosniff"]
    }
}

extension Releases {
    /// Adds `GET` and `HEAD /mac/{file}`. Every other name, and every name when the directory isn't set, is a bare 404.
    func register(on router: Router<BureauRequestContext>, limiter: RateLimiter, proxies: TrustedProxies) {
        let fileIO = FileIO()
        let path = RouterPath(stringLiteral: "\(Wire.Outer.macReleases)/:file")

        enum Lookup { case found(name: String, path: String, size: Int), refused(Response) }

        @Sendable func lookup(_ request: Request, _ context: BureauRequestContext) async -> Lookup {
            let ip = await proxies.clientAddress(peer: context.remoteAddress?.ipAddress, forwarded: request.headers[cfConnectingIP])
            if case .limited(let retryAfter) = limiter.take("mac/\(ip)") {
                return .refused(Response(status: .tooManyRequests, headers: [.retryAfter: String(retryAfter)]))
            }
            guard let name = context.parameters.get("file"), let file = file(named: name) else {
                return .refused(Response(status: .notFound))
            }
            return .found(name: name, path: file.path, size: file.size)
        }

        router.get(path) { request, context -> Response in
            switch await lookup(request, context) {
            case .refused(let response): return response
            case .found(let name, let path, let size):
                let body = try await fileIO.loadFile(path: path, context: context)
                return Response(status: .ok, headers: headers(for: name, size: size), body: body)
            }
        }
        router.head(path) { request, context -> Response in
            switch await lookup(request, context) {
            case .refused(let response): return response
            case .found(let name, _, let size): return Response(status: .ok, headers: headers(for: name, size: size))
            }
        }
    }
}
