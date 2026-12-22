// swift-tools-version: 6.2
import PackageDescription

/// `bureau`, the command-line client. M1 is Mac only, since it reads and writes through BureauKit (Apple platforms):
/// its own replica, synced with the server as a device of its own, its token in the Keychain.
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
            ]
        ),
        .executableTarget(
            name: "bureau",
            dependencies: [
                "BureauCLIKit",
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauKit", package: "BureauKit"),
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
            ]
        ),
    ]
)
