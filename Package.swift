// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DBGram",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DBGram", targets: ["DBGram"]),
        .library(name: "DBMLKit", targets: ["DBMLKit"]),
        .library(name: "SchmKit", targets: ["SchmKit"]),
        .library(name: "SchmConvert", targets: ["SchmConvert"]),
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
        // `dbgram convert`: DBML (DBGram 1.x) and Moon Modeler (.dmm, MongoGram) to Schematic.
        .target(
            name: "SchmConvert",
            dependencies: ["DBMLKit", "SchmKit", "DBGramCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "DBGram",
            dependencies: ["DBGramCore", "SchmKit", "SchmConvert"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "DBMLKitTests", dependencies: ["DBMLKit"]),
        .testTarget(
            name: "DBGramCoreTests",
            dependencies: ["DBGramCore", "SchmKit"]
        ),
        .testTarget(
            name: "SchmConvertTests",
            dependencies: ["SchmConvert", "DBMLKit", "SchmKit", "DBGramCore"],
            resources: [.copy("Fixtures")]
        ),
        .testTarget(
            name: "SchmKitTests",
            dependencies: ["SchmKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
