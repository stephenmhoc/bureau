// swift-tools-version: 6.2
import PackageDescription

/// `bureau`, the command-line client. On a Mac it's a device of its own, with a replica synced through BureauKit and its
/// token in the Keychain. On Linux, for cloud agents, it acts only as the agent whose key is in `BUREAU_KEY`.
let package = Package(
    name: "BureauCLI",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "bureau", targets: ["bureau"]),
    ],
    dependencies: [
        .package(path: "../Packages/BureauCore"),
        .package(path: "../Packages/BureauClient"),
        .package(path: "../Packages/BureauEngine"),
        .package(path: "../Packages/BureauKit"),
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0"),
    ],
    targets: [
        /// Everything but argument parsing, so tests reach it: resolving names and ids, mapping `add` to a placement,
        /// formatting, and the session that opens the replica and syncs.
        .target(
            name: "BureauCLIKit",
            dependencies: [
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "BureauKit", package: "BureauKit"),
                .product(name: "BureauAgent", package: "BureauKit"),
            ]
        ),
        .executableTarget(
            name: "bureau",
            dependencies: [
                "BureauCLIKit",
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauKit", package: "BureauKit"),
                .product(name: "BureauAgent", package: "BureauKit"),
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .testTarget(
            name: "BureauCLIKitTests",
            dependencies: [
                "BureauCLIKit",
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "BureauKit", package: "BureauKit"),
                .product(name: "BureauAgent", package: "BureauKit"),
            ]
        ),
    ]
)
