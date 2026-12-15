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
    targets: [
        .target(name: "DBMLKit"),
        .target(name: "SchmKit"),
        .executableTarget(
            name: "DBGram",
            dependencies: ["DBMLKit"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "DBMLKitTests", dependencies: ["DBMLKit"]),
        .testTarget(
            name: "SchmKitTests",
            dependencies: ["SchmKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
