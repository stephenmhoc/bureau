// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BureauCore",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "BureauCore", targets: ["BureauCore"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-crypto.git", from: "3.10.0"),
    ],
    targets: [
        .target(
            name: "BureauCore",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")]
        ),
        .testTarget(name: "BureauCoreTests", dependencies: ["BureauCore"]),
    ]
)
