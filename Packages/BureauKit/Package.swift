// swift-tools-version: 6.2
import PackageDescription

/// What the Mac and iPhone apps share above the engine: typed records, the built-in lists, the library the views
/// observe, the sync engine, credentials, and the parsers for Quick Entry and repeating to-dos. Apple platforms;
/// on Linux only what `bureau mcp` needs, without sync, the Keychain or images.
let package = Package(
    name: "BureauKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "BureauKit", targets: ["BureauKit"]),
        // On its own, so the CLI and the extensions don't carry a Markdown renderer.
        .library(name: "BureauPublish", targets: ["BureauPublish"]),
        // The tools agents are given, for `bureau mcp` and for the server's own address for agents on the web.
        .library(name: "BureauAgent", targets: ["BureauAgent"]),
    ],
    dependencies: [
        .package(path: "../BureauCore"),
        .package(path: "../BureauEngine"),
        .package(path: "../BureauClient"),
        .package(path: "../GhostKit"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "BureauKit",
            dependencies: [
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(name: "BureauKitTests", dependencies: ["BureauKit"]),
        .target(
            name: "BureauPublish",
            dependencies: [
                "BureauKit",
                .product(name: "GhostKit", package: "GhostKit"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .target(
            name: "BureauAgent",
            dependencies: [
                "BureauKit",
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
            ]
        ),
        .testTarget(name: "BureauPublishTests", dependencies: ["BureauPublish"]),
    ]
)
