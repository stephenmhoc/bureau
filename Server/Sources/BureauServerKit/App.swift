import BureauWire
import BureauCore
import BureauEngine
import Foundation
import Hummingbird
import Logging

/// The parts of a running server, so tests can reach the store and the notifier.
public struct ServerParts: Sendable {
    public let config: ServerConfig
    public let store: ServerStore
    public let notifier: SeqNotifier
    public let inner: InnerRouter

    public init(config: ServerConfig, logger: Logger = Logger(label: "bureau")) throws {
        self.config = config
        store = try ServerStore(path: config.databasePath)
        notifier = SeqNotifier(seq: try store.currentSeq())
        inner = InnerRouter(store: store, devices: config.devices, notifier: notifier,
                            replay: ReplayGuard(window: config.replayWindow), waitTimeout: config.waitTimeout, logger: logger)
    }
}

/// The outer HTTP surface. Only three things are reachable without the envelope: the public key config, the
/// sealed endpoint itself, and a health check that says nothing.
public func buildRouter(_ parts: ServerParts) -> Router<BasicRequestContext> {
    let router = Router()
    let keys = parts.config.keys
    let keyConfig = keys.config.encoded
    let inner = parts.inner
    let maxBody = parts.config.maxBodyBytes

    router.get(RouterPath(stringLiteral: Wire.Outer.health)) { _, _ in "ok" }

    router.get(RouterPath(stringLiteral: Wire.Outer.keyConfig)) { _, _ in
        Response(status: .ok, headers: [.contentType: Wire.Outer.keyConfigType, .cacheControl: "no-store"],
                 body: .init(byteBuffer: ByteBuffer(bytes: keyConfig)))
    }

    router.post(RouterPath(stringLiteral: Wire.Outer.sealed)) { request, context -> Response in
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
            innerResponse = await inner.handle(innerRequest)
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
    Application(
        router: buildRouter(parts),
        configuration: .init(address: .hostname(parts.config.host, port: parts.config.port), serverName: nil),
        logger: logger
    )
}
