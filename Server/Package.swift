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
        .package(url: "https://github.com/hummingbird-project/hummingbird.git", from: "2.0.0"),
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.10.0"),
    ],
    targets: [
        .target(
            name: "BureauServerKit",
            dependencies: [
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "BureauWire", package: "BureauClient"),
                .product(name: "Hummingbird", package: "hummingbird"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .executableTarget(name: "BureauServer", dependencies: ["BureauServerKit"]),
        .testTarget(
            name: "BureauServerTests",
            dependencies: [
                "BureauServerKit",
                .product(name: "BureauClient", package: "BureauClient"),
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "BureauEngine", package: "BureauEngine"),
                .product(name: "HummingbirdTesting", package: "hummingbird"),
            ]
        ),
    ]
)
