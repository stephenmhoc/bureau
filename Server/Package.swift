// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BureauServer",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "BureauServer", targets: ["BureauServer"]),
    ],
    dependencies: [
        .package(path: "../Packages/BureauCore"),
        .package(path: "../Packages/BureauEngine"),
        .package(path: "../Packages/BureauClient"),
        .package(path: "../Packages/BureauKit"),
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.10.0"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
        .package(url: "https://github.com/apple/swift-http-types.git", from: "1.0.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.0.0"),
        .package(url: "https://github.com/swift-server/async-http-client.git", from: "1.24.0"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", from: "2.27.0"),
        .package(url: "https://github.com/apple/swift-certificates.git", from: "1.5.0"),
        .package(url: "https://github.com/swift-server/swift-service-lifecycle.git", from: "2.0.0"),
    ],
    targets: [
        .target(
            name: "BureauServerKit",
            dependencies: [
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "BureauWire", package: "BureauClient"),
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauKit", package: "BureauKit"),
                .product(name: "BureauAgent", package: "BureauKit"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "HummingbirdCore", package: "hummingbird"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "GRDB", package: "GRDB.swift"),
                .product(name: "HTTPTypes", package: "swift-http-types"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "AsyncHTTPClient", package: "async-http-client"),
                .product(name: "ServiceLifecycle", package: "swift-service-lifecycle"),
            ]
        ),
        .executableTarget(name: "BureauServer", dependencies: ["BureauServerKit"]),
        .testTarget(
            name: "BureauServerTests",
            dependencies: [
                "BureauServerKit",
                .product(name: "BureauAgent", package: "BureauKit"),
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
                // Stands in for Apple's push service.
                .product(name: "HummingbirdHTTP2", package: "hummingbird"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSL", package: "swift-nio-ssl"),
                .product(name: "X509", package: "swift-certificates"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
    ]
)
