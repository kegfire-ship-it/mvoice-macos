// swift-tools-version: 5.9
// transcribe-cpp-swift (MIT). Своя копия mVoice; движок — релиз handy-computer/transcribe.cpp.

import PackageDescription

let package = Package(
    name: "transcribe-cpp-swift",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "TranscribeCpp", targets: ["TranscribeCpp"]),
    ],
    targets: [
        // Локальная копия macOS-части релиза v0.1.2 (zip sha256 4092276c…4bb8).
        // В оригинальном zip нет симлинков фреймворка (Versions/Current — папка),
        // из-за этого -exportArchive падает. Как пересобрать — UPSTREAM.md.
        .binaryTarget(
            name: "CTranscribe",
            path: "TranscribeCpp.xcframework"
        ),
        .target(
            name: "TranscribeCpp",
            dependencies: ["CTranscribe"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Foundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
            ]
        ),
    ]
)
