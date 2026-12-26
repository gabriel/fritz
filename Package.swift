// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "Fritz",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "Bonsplit", targets: ["Bonsplit"]),
        .library(name: "FritzChatCore", targets: ["FritzChatCore"]),
        .library(name: "FritzChatMarkdown", targets: ["FritzChatMarkdown"]),
        .library(name: "FritzChatUI", targets: ["FritzChatUI"]),
        .library(name: "FritzUI", targets: ["FritzUI"]),
        .library(name: "FritzState", targets: ["FritzState"]),
        .library(name: "Fritz", targets: ["Fritz"]),
        .library(name: "FritzUpdates", targets: ["FritzUpdates"]),
    ],
    dependencies: [
        .package(url: "https://github.com/gabriel/model-catalog.git", revision: "f782a0edaf626262965bc511b6fc746bbd8ab46d"),
        .package(url: "https://github.com/gonzalezreal/textual", exact: "0.5.0"),
        .package(url: "https://github.com/gabriel/swift-forms-ui.git", revision: "5e31d464141e9e1037fb8adc91d1a4c541dd707a"),
        .package(url: "https://github.com/gabriel/swift-settings-ui.git", exact: "0.1.8"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.1"),
    ],
    targets: [
        .target(name: "BonsplitPalette", path: "Packages/Bonsplit/Sources/BonsplitPalette", swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "Bonsplit", dependencies: ["BonsplitPalette"], path: "Packages/Bonsplit/Sources/Bonsplit", swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "BonsplitTests", dependencies: ["Bonsplit"], path: "Packages/Bonsplit/Tests/BonsplitTests", swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "FritzChatCore", dependencies: [
            .product(name: "ModelCatalogTypes", package: "model-catalog"),
            .product(name: "ModelCatalogUpdates", package: "model-catalog"),
        ]),
        .target(name: "FritzChatMarkdown", dependencies: [.product(name: "Textual", package: "textual")]),
        .target(name: "FritzChatUI", dependencies: [
            "FritzChatCore", "BonsplitPalette", .product(name: "FormsUI", package: "swift-forms-ui"),
        ]),
        .target(name: "FritzUI", dependencies: [
            "FritzChatUI", "Fritz", .product(name: "FormsUI", package: "swift-forms-ui"),
            .product(name: "SettingsUI", package: "swift-settings-ui"),
        ]),
        .testTarget(name: "FritzUISnapshotTests", dependencies: [
            "FritzUI", "FritzChatUI", "Bonsplit",
            .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
        ], path: "tests/FritzUISnapshotTests", exclude: ["__Snapshots__"]),
        .testTarget(name: "FritzUITests", dependencies: ["FritzUI"], path: "tests/FritzUITests"),
        .target(name: "FritzState", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "FritzStateTests", dependencies: ["FritzState"], path: "tests/FritzStateTests"),
        .target(name: "Fritz", dependencies: [
            "FritzChatCore", .product(name: "ModelCatalog", package: "model-catalog"),
        ]),
        .target(name: "FritzUpdates", dependencies: [
            .product(name: "Sparkle", package: "Sparkle"),
            .product(name: "SettingsUI", package: "swift-settings-ui"),
        ]),
        .testTarget(name: "FritzTests", dependencies: [
            "Fritz", "FritzUpdates", .product(name: "ModelCatalog", package: "model-catalog"),
        ], path: "tests/FritzTests"),
    ]
)
