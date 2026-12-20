// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BureauEngine",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "BureauEngine", targets: ["BureauEngine"]),
    ],
    dependencies: [
        .package(path: "../BureauCore"),
        .package(url: "https://github.com/groue/GRDB.swift.git", from: "7.0.0"),
    ],
    targets: [
        .target(
            name: "BureauEngine",
            dependencies: [
                .product(name: "BureauCore", package: "BureauCore"),
                .product(name: "GRDB", package: "GRDB.swift"),
            ]
        ),
        .testTarget(name: "BureauEngineTests", dependencies: ["BureauEngine"]),
    ]
)
