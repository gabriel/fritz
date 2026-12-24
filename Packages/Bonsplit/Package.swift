// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "Bonsplit",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "Bonsplit",
            targets: ["Bonsplit"]
        ),
    ],
    targets: [
        .target(name: "BonsplitPalette"),
        .target(
            name: "Bonsplit",
            dependencies: ["BonsplitPalette"],
            path: "Sources/Bonsplit"
        ),
        .testTarget(
            name: "BonsplitTests",
            dependencies: ["Bonsplit"],
            path: "Tests/BonsplitTests"
        ),
    ]
)
