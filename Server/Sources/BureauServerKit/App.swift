import BureauWire
import BureauCore
import BureauEngine
import BureauKit
import Foundation
import Hummingbird
import Logging
import HTTPTypes
import NIOCore

/// The parts of a running server, so tests can reach the store and the notifier.
public struct ServerParts: Sendable {
    public let config: ServerConfig
    public let store: ServerStore
    public let auth: AuthStore
    public let notifier: SeqNotifier
    public let limiters: Limiters
    public let blobs: BlobService?
    /// nil without a folder to read, or anywhere to keep the pictures.
    public let remarkable: RemarkableImporter?
    public let notices: Notices
    public let inner: InnerRouter

    public init(config: ServerConfig, logger: Logger = Logger(label: "bureau")) throws {
        self.config = config
        store = try ServerStore(path: config.databasePath, timeZone: config.timeZone, nextCopy: NextCopy.onServer)
        auth = try AuthStore(db: store.db)
        let skipped = try auth.importLegacy(config.devices.entries)
        for name in skipped {
            logger.warning("devices file entry ignored: the database already has this device", metadata: ["device": "\(name)"])
        }
        // Without an address there's no switch in Settings, so one set up again later starts off, as the first did.
        if config.webAgents?.url == nil, auth.webIsOn { try auth.setWeb(false) }
        notifier = SeqNotifier(seq: try store.currentSeq())
        limiters = Limiters(config.rateLimits)
        blobs = if let directory = config.blobsDirectory {
            BlobService(files: try BlobFiles(directory: directory), store: store, notifier: notifier, maxBytes: config.maxBlobBytes)
        } else { nil }
        remarkable = if let blobs, let source = config.remarkable { RemarkableImporter(source: source, blobs: blobs, store: store, notifier: notifier) } else { nil }
        notices = try Notices(store: store, sender: config.apns.map { APNsSender($0) }, logger: logger)
        inner = InnerRouter(store: store, auth: auth, notifier: notifier, blobs: blobs, limiters: limiters,
                            replay: ReplayGuard(window: config.replayWindow), waitTimeout: config.waitTimeout, logger: logger,
                            agentAddress: config.webAgents?.url?.absoluteString, notices: notices)
    }
}

/// A request context that knows the connection's peer address, for rate limiting.
public struct BureauRequestContext: RequestContext, RemoteAddressRequestContext {
    public var coreContext: CoreRequestContextStorage
    public let remoteAddress: SocketAddress?

    public init(source: ApplicationRequestContextSource) {
        coreContext = .init(source: source)
        remoteAddress = source.channel.remoteAddress
    }
}

/// The outer HTTP surface. Only five things are reachable without the envelope: the public key config, the sealed
/// endpoint itself, a health check that says nothing, encrypted blobs for whoever holds a ticket from a sealed
/// request, and the Mac app's public update files under `/mac/`.
public func buildRouter(_ parts: ServerParts) -> Router<BureauRequestContext> {
    let router = Router(context: BureauRequestContext.self)
    let keys = parts.config.keys
    let keyConfig = keys.config.encoded
    let inner = parts.inner
    let maxBody = parts.config.maxBodyBytes
    let proxies = parts.config.trustedProxies
    let limiters = parts.limiters

    router.get(RouterPath(stringLiteral: Wire.Outer.health)) { _, _ in "ok" }

    router.get(RouterPath(stringLiteral: Wire.Outer.keyConfig)) { _, _ in
        Response(status: .ok, headers: [.contentType: Wire.Outer.keyConfigType, .cacheControl: "no-store"],
                 body: .init(byteBuffer: ByteBuffer(bytes: keyConfig)))
    }

    if let directory = parts.config.releasesDirectory {
        Releases(directory: directory).register(on: router, limiter: limiters.perIP, proxies: proxies)
    }

    parts.blobs?.register(on: router, limiter: limiters.perIP, proxies: proxies)

    router.post(RouterPath(stringLiteral: Wire.Outer.sealed)) { request, context -> Response in
        let cfIP = request.headers[cfConnectingIP]
        let ip = await proxies.clientAddress(peer: context.remoteAddress?.ipAddress, forwarded: cfIP)
        // Before anything is opened: every request from this address, and addresses that keep failing auth.
        for limiter in [limiters.failures, limiters.perIP] {
            let decision = limiter === limiters.failures ? limiter.check("ip/\(ip)") : limiter.take("ip/\(ip)")
            if case .limited(let retryAfter) = decision {
                return Response(status: .tooManyRequests, headers: [.retryAfter: String(retryAfter), .cacheControl: "no-store"])
            }
        }
        guard request.headers[.contentType]?.hasPrefix(Wire.Outer.requestType) == true else {
            return Response(status: .unsupportedMediaType)
        }
        let buffer = try await request.body.collect(upTo: maxBody)
        let opened: Envelope.OpenedRequest
        do {
            opened = try Envelope.open(Data(buffer.readableBytesView), keys: keys.privateKeys())
        } catch {
            // Nothing to seal a reply with. Say as little as possible.
            context.logger.info("sealed request refused", metadata: ["reason": "\(error)"])
            return Response(status: .badRequest)
        }
        let innerResponse: BinaryHTTP.Response
        if let innerRequest = try? BinaryHTTP.decodeRequest(opened.plaintext) {
            innerResponse = await inner.handle(innerRequest, clientIP: ip)
        } else {
            innerResponse = InnerRouter.error(400, "malformed inner request")
        }
        let sealed = try opened.sealResponse(BinaryHTTP.encode(innerResponse))
        return Response(status: .ok, headers: [.contentType: Wire.Outer.responseType, .cacheControl: "no-store"],
                        body: .init(byteBuffer: ByteBuffer(bytes: sealed)))
    }
    return router
}

public func buildApplication(_ parts: ServerParts, logger: Logger = Logger(label: "bureau")) -> some ApplicationProtocol {
    var app = Application(
        router: buildRouter(parts),
        configuration: .init(address: .hostname(parts.config.host, port: parts.config.port), serverName: nil),
        logger: logger
    )
    if let config = parts.config.webAgents {
        do { app.addServices(WebAgentsService(app: try buildWebAgents(parts, config, logger: logger), logger: logger)) } catch {
            logger.error("agents on the web can't connect", metadata: ["error": "\(type(of: error))"])
        }
    }
    return app
}

/// Set by cloudflared to the client's address. Believed only from a trusted proxy.
let cfConnectingIP = HTTPField.Name("CF-Connecting-IP")!
