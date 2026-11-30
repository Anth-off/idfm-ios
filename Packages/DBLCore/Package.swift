// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DBLCore",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "DBLCore", targets: ["DBLCore"]),
    ],
    targets: [
        .target(name: "DBLCore"),
        .testTarget(name: "DBLCoreTests", dependencies: ["DBLCore"]),
    ]
)
