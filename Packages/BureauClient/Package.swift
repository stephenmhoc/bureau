// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BureauClient",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        /// Routes, headers and long-poll messages of the sealed protocol. No networking; the server uses this.
        .library(name: "BureauWire", targets: ["BureauWire"]),
        /// A URLSession client that seals every request to a pinned server key.
        .library(name: "BureauClient", targets: ["BureauClient"]),
    ],
    dependencies: [
        .package(path: "../BureauCore"),
    ],
    targets: [
        .target(name: "BureauWire", dependencies: [.product(name: "BureauCore", package: "BureauCore")]),
        .target(
            name: "BureauClient",
            dependencies: ["BureauWire", .product(name: "BureauCore", package: "BureauCore")]
        ),
        .testTarget(name: "BureauClientTests", dependencies: ["BureauClient", .product(name: "BureauCore", package: "BureauCore")]),
    ]
)
