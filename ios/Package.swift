// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "EchoNestCore",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "PlaybackCore", targets: ["PlaybackCore"]),
        .library(name: "EchoNestUI", targets: ["EchoNestUI"])
    ],
    dependencies: [
        .package(url: "https://github.com/jaywcjlove/ffmpeg-kit",
                 revision: "0bd85df8f9693061f6f979414662baaf876a3e20")
    ],
    targets: [
        .target(name: "PlaybackCore", dependencies: [
            .product(name: "ffmpegkit", package: "ffmpeg-kit")
        ]),
        .target(name: "EchoNestUI", dependencies: ["PlaybackCore"], resources: [.process("Resources")]),
        .testTarget(name: "PlaybackCoreTests", dependencies: ["PlaybackCore"]),
        .testTarget(name: "EchoNestUITests", dependencies: ["EchoNestUI"])
    ]
)
