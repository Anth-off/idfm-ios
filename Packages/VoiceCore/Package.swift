// swift-tools-version:5.9
import PackageDescription

// Le cœur de Témoin, testé sur Mac : détection des voix, découpe, nettoyage du son,
// fichiers audio, empreintes et horodatage certifié.
let package = Package(
    name: "VoiceCore",
    platforms: [.iOS("18.0"), .macOS(.v14)],
    products: [
        .library(name: "VoiceCore", targets: ["VoiceCore"]),
    ],
    targets: [
        .target(name: "VoiceCore"),
        .testTarget(name: "VoiceCoreTests", dependencies: ["VoiceCore"]),
    ]
)
