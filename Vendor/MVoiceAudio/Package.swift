// swift-tools-version: 6.0
import PackageDescription

// MVoiceAudio — копия библиотеки FluidAudio от FluidInference (Apache-2.0, см. LICENSE и NOTICE).
// mVoice держит свою копию: без зависимости от чужих GitHub-репозиториев и без
// добавок FluidVoice (их моделей Fluid Parakeet). Только библиотека, без CLI и тестов.
let package = Package(
    name: "MVoiceAudio",
    platforms: [
        .macOS(.v14),
        .iOS(.v17),
    ],
    products: [
        .library(
            name: "MVoiceAudio",
            targets: ["MVoiceAudio"]
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/huggingface/swift-transformers", from: "1.3.0"),
    ],
    targets: [
        .target(
            name: "MVoiceAudio",
            dependencies: [
                "FastClusterWrapper",
                "MachTaskSelfWrapper",
                .product(name: "Tokenizers", package: "swift-transformers"),
            ],
            path: "Sources/MVoiceAudio",
            exclude: [
                "Frameworks",
            ]
        ),
        .target(
            name: "FastClusterWrapper",
            path: "Sources/FastClusterWrapper",
            publicHeadersPath: "include"
        ),
        .target(
            name: "MachTaskSelfWrapper",
            path: "Sources/MachTaskSelfWrapper",
            publicHeadersPath: "include"
        ),
    ],
    cxxLanguageStandard: .cxx17
)
