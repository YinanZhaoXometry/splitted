// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SplittedCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "SplittedCore", targets: ["SplittedCore"]),
    ],
    targets: [
        .target(name: "SplittedCore"),
        .testTarget(name: "SplittedCoreTests", dependencies: ["SplittedCore"]),
    ]
)
