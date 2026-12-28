// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "EchoNestCore",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [
        .library(name: "PlaybackCore", targets: ["PlaybackCore"]),
        .library(name: "EchoNestUI", targets: ["EchoNestUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/jaywcjlove/ffmpeg-kit",
                 revision: "0bd85df8f9693061f6f979414662baaf876a3e20"),
        .package(url: "https://github.com/kmgcc/melismakit.git", from: "1.0.0")
    ],
    targets: [
        .target(name: "PlaybackCore", dependencies: [
            .product(name: "ffmpegkit", package: "ffmpeg-kit")
        ], swiftSettings: [.swiftLanguageMode(.v5)]),
        .target(name: "EchoNestUI", dependencies: [
            "PlaybackCore",
            .product(name: "MelismaKit", package: "melismakit"),
            .product(name: "MelismaModel", package: "melismakit"),
            .product(name: "MelismaFormats", package: "melismakit"),
            .product(name: "MelismaBackground", package: "melismakit"),
            .product(name: "MelismaControls", package: "melismakit"),
            .product(name: "MelismaStage", package: "melismakit")
        ], resources: [.process("Resources")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "PlaybackCoreTests", dependencies: ["PlaybackCore"],
                    swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "EchoNestUITests", dependencies: [
            "EchoNestUI",
            .product(name: "MelismaFormats", package: "melismakit")
        ],
                    swiftSettings: [.swiftLanguageMode(.v5)])
    ]
)
