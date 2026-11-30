// swift-tools-version: 5.9
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
    name: "mVoice",
    platforms: [
        .macOS("15.0"),
    ],
    dependencies: [
        .package(path: "Vendor/MVoiceAudio"),
        .package(path: "Vendor/transcribe-cpp-swift"),
    ],
    targets: [
        .target(
            name: "CoreAudioCaptureSupport",
            path: "Sources/CoreAudioCaptureSupport",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
            ]
        ),
        .executableTarget(
            name: "mVoice",
            dependencies: [
                "CoreAudioCaptureSupport",
                "MVoiceAudio",
                .product(name: "TranscribeCpp", package: "transcribe-cpp-swift"),
            ],
            resources: [
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
            ]
        ),
    ]
)
