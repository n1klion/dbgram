// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DBGram",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DBGram", targets: ["DBGram"]),
        .library(name: "DBMLKit", targets: ["DBMLKit"]),
        .library(name: "SchmKit", targets: ["SchmKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),
    ],
    targets: [
        .target(name: "DBMLKit"),
        .target(name: "SchmKit"),
        // App logic without UI: the diagram model, auto layout, layout storage and diagnostics formatting.
        .target(
            name: "DBGramCore",
            dependencies: ["SchmKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // Update channel and feed rules; no UI and no Sparkle, so they can be unit-tested.
        .target(name: "UpdateKit"),
        .executableTarget(
            name: "DBGram",
            dependencies: [
                "DBGramCore", "SchmKit", "UpdateKit",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "DBMLKitTests", dependencies: ["DBMLKit"]),
        .testTarget(name: "UpdateKitTests", dependencies: ["UpdateKit"]),
        .testTarget(
            name: "DBGramCoreTests",
            dependencies: ["DBGramCore", "SchmKit"]
        ),
        .testTarget(
            name: "SchmKitTests",
            dependencies: ["SchmKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
