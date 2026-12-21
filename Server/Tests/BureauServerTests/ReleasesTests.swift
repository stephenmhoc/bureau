import BureauServerKit
import Crypto
import Foundation
import Hummingbird
import HummingbirdTesting
import Testing

/// `GET /mac/<file>`: the Mac app's update feed and disk images, served in the clear.
@Suite struct ReleasesRoute {
    /// A server whose releases folder holds a feed, two images, and things it must never serve.
    func withServer(releases: Bool = true, _ body: @Sendable (any TestClientProtocol, URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "bureau-releases-\(UUID().uuidString)")
        let mac = root.appending(path: "mac")
        try FileManager.default.createDirectory(at: mac, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("<rss/>".utf8).write(to: mac.appending(path: "appcast.xml"))
        try Data(repeating: 7, count: 300_000).write(to: mac.appending(path: "Bureau-0.2.0.dmg"))
        try Data("latest".utf8).write(to: mac.appending(path: "Bureau.dmg"))
        try Data("secret".utf8).write(to: root.appending(path: "server.key"))
        try Data("notes".utf8).write(to: mac.appending(path: "notes.html"))
        try FileManager.default.createSymbolicLink(at: mac.appending(path: "Bureau-link.dmg"),
                                                   withDestinationURL: root.appending(path: "server.key"))

        let keys = try KeyRing(current: (id: 1, privateKey: Curve25519.KeyAgreement.PrivateKey().rawRepresentation))
        let config = ServerConfig(keys: keys, devices: try DeviceRegistry(), databasePath: nil, host: "127.0.0.1", port: 0,
                                  releasesDirectory: releases ? mac.path : nil)
        try await buildApplication(try ServerParts(config: config)).test(.router) { client in try await body(client, mac) }
    }

    @Test func servesTheFeedAndImages() async throws {
        try await withServer { client, _ in
            try await client.execute(uri: "/mac/appcast.xml", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "application/xml; charset=utf-8")
                #expect(response.headers[.cacheControl] == "no-cache")
                #expect(String(buffer: response.body) == "<rss/>")
            }
            try await client.execute(uri: "/mac/Bureau-0.2.0.dmg", method: .get) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentType] == "application/x-apple-diskimage")
                #expect(response.headers[.contentLength] == "300000")
                #expect(response.headers[.cacheControl]?.contains("immutable") == true)
                #expect(response.body.readableBytes == 300_000)
            }
            try await client.execute(uri: "/mac/Bureau.dmg", method: .head) { response in
                #expect(response.status == .ok)
                #expect(response.headers[.contentLength] == "6")
                #expect(response.headers[.cacheControl] == "no-cache")
                #expect(response.body.readableBytes == 0)
            }
        }
    }

    @Test func refusesEverythingElse() async throws {
        try await withServer { client, _ in
            for uri in ["/mac/notes.html", "/mac/Bureau-link.dmg", "/mac/Bureau-9.9.dmg", "/mac/", "/mac",
                        "/mac/..%2Fserver.key", "/mac/../server.key", "/mac/Bureau-..dmg", "/mac/Bureau-a%2Fb.dmg"] {
                try await client.execute(uri: uri, method: .get) { response in
                    #expect(response.status == .notFound, "\(uri)")
                }
            }
        }
    }

    @Test func absentWithoutAFolder() async throws {
        try await withServer(releases: false) { client, _ in
            try await client.execute(uri: "/mac/appcast.xml", method: .get) { response in
                #expect(response.status == .notFound)
            }
        }
    }

    @Test func namesItWillServe() {
        for name in ["appcast.xml", "Bureau.dmg", "Bureau-0.2.0.dmg", "Bureau-1.0.0-beta.1.dmg"] {
            #expect(Releases.contentType(for: name) != nil, "\(name)")
        }
        for name in ["", "appcast.xml.bak", "Bureau-.dmg", "Bureau-..dmg", "Bureau-a/b.dmg", "BureauX.dmg",
                     ".Bureau.dmg", "bureau.dmg", "Bureau-1 .dmg", "Bureau-é.dmg", "server.key"] {
            #expect(Releases.contentType(for: name) == nil, "\(name)")
        }
    }
}
