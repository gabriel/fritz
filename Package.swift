// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "Fritz",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "FritzState", targets: ["FritzState"]),
        .library(name: "Fritz", targets: ["Fritz"]),
        .library(name: "FritzModelsRuntime", targets: ["FritzModelsRuntime"]),
        .library(name: "FritzUpdates", targets: ["FritzUpdates"]),
    ],
    dependencies: [
        .package(url: "https://github.com/gabriel/swift-component-catalog.git", revision: "8dfe3699982a9f95148dc5141ce0aeacd1751d7e"),
        .package(url: "https://github.com/gabriel/model-catalog.git", revision: "47fb4c3ef0d6fed82a1e302c0b4ac33fd081be86"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .testTarget(name: "FritzUISnapshotTests", dependencies: [
            "Fritz",
            .product(name: "FritzUI", package: "swift-component-catalog"),
            .product(name: "FritzChatUI", package: "swift-component-catalog"),
            .product(name: "Bonsplit", package: "swift-component-catalog"),
            .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
        ], path: "tests/FritzUISnapshotTests", exclude: ["__Snapshots__"]),
        .target(name: "FritzState", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "FritzStateTests", dependencies: ["FritzState"], path: "tests/FritzStateTests"),
        .target(name: "Fritz", dependencies: [
            .product(name: "FritzChatCore", package: "swift-component-catalog"),
            .product(name: "FritzModelCore", package: "swift-component-catalog"),
        ]),
        .target(name: "FritzModelsRuntime", dependencies: [
            "Fritz", .product(name: "FritzUI", package: "swift-component-catalog"),
        ]),
        .testTarget(name: "FritzModelsRuntimeTests", dependencies: ["Fritz", "FritzModelsRuntime"],
                    path: "tests/FritzModelsRuntimeTests"),
        .target(name: "FritzUpdates", dependencies: [
            .product(name: "Sparkle", package: "Sparkle"),
            .product(name: "FritzUpdateUI", package: "swift-component-catalog"),
        ]),
        .testTarget(name: "FritzTests", dependencies: [
            "Fritz", "FritzUpdates",
            .product(name: "FritzModelCore", package: "swift-component-catalog"),
            .product(name: "ModelCatalog", package: "model-catalog"),
        ], path: "tests/FritzTests"),
    ]
)
