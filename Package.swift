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
        .package(url: "https://github.com/gabriel/swift-component-catalog.git", revision: "2b869022270e3c7a2b4414a84b51775438eb9b54"),
        .package(url: "https://github.com/gabriel/model-catalog.git", revision: "2f26ea69dea730cff111d7cecf44aa9dc707bdbc"),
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
