// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LigneCore",
    defaultLocalization: "fr",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "LigneCore", targets: ["LigneCore"]),
    ],
    targets: [
        .target(
            name: "LigneCore",
            resources: [.process("Resources")]
        ),
        .testTarget(
            name: "LigneCoreTests",
            dependencies: ["LigneCore"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
