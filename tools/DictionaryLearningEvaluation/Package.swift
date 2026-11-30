// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "DictionaryLearningEvaluation",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../../Vendor/MVoiceAudio"),
    ],
    targets: [
        .executableTarget(
            name: "Evaluate", dependencies: [.product(name: "MVoiceAudio", package: "MVoiceAudio")]
        ),
        .executableTarget(
            name: "PersonalProof", dependencies: [.product(name: "MVoiceAudio", package: "MVoiceAudio")]
        ),
    ]
)
