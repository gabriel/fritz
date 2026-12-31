// swift-tools-version: 6.3
import PackageDescription

let package = Package(
    name: "FritzApp",
    platforms: [.macOS(.v15)],
    products: [.executable(name: "FritzApp", targets: ["FritzApp"])],
    dependencies: [
        .package(name: "Fritz", path: ".."),
        .package(name: "Freefall", path: "../vendor/freefall"),
        .package(url: "https://github.com/gabriel/swift-component-catalog.git", revision: "72f2ef087f5fd5d52ed37a65951649bff6ca5bb3"),
        .package(url: "https://github.com/gabriel/swift-forms-ui.git", revision: "5381551fcaeff3134faa511e9536d2283e6c6bd0"),
        .package(url: "https://github.com/gabriel/swift-settings-ui.git", exact: "0.1.9"),
        .package(url: "https://github.com/gabriel/swift-toast.git", exact: "0.1.1"),
        .package(url: "https://github.com/rel-me/swift-openui.git", exact: "0.1.0"),
        .package(url: "https://github.com/pointfreeco/swift-snapshot-testing", exact: "1.19.7"),
        .package(url: "https://github.com/twostraws/Inferno", revision: "a40c7a0bdec03aae1bd0b96c41d6a75451bafd2c"),
    ],
    targets: [
        .executableTarget(name: "FritzApp", dependencies: [
            .product(name: "Bonsplit", package: "swift-component-catalog"),
            .product(name: "FritzState", package: "Fritz"),
            .product(name: "Fritz", package: "Fritz"),
            .product(name: "FreefallCore", package: "Freefall"),
            .product(name: "FreefallClient", package: "Freefall"),
            .product(name: "FritzUI", package: "swift-component-catalog"),
            .product(name: "FritzModelsRuntime", package: "Fritz"),
            .product(name: "FritzUpdates", package: "Fritz"),
            .product(name: "FritzUpdateUI", package: "swift-component-catalog"),
            .product(name: "FormsUI", package: "swift-forms-ui"),
            .product(name: "SettingsUI", package: "swift-settings-ui"),
            .product(name: "ToastUI", package: "swift-toast"),
            .product(name: "FritzChatMarkdown", package: "swift-component-catalog"),
            .product(name: "OpenUI", package: "swift-openui"),
            .product(name: "Inferno", package: "Inferno"),
        ], path: "Sources/Fritz", resources: [.copy("Skills"), .copy("Browser/BrowserTools.js")]),
        .testTarget(name: "FritzTests", dependencies: ["FritzApp"]),
        .testTarget(name: "FritzDialogSnapshotTests", dependencies: [
            "FritzApp",
            .product(name: "FritzChatUI", package: "swift-component-catalog"),
            .product(name: "SnapshotTesting", package: "swift-snapshot-testing"),
        ], exclude: ["__Snapshots__"]),
    ]
)
