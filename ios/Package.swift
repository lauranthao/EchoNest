// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "EchoNestCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "PlaybackCore", targets: ["PlaybackCore"]),
        .library(name: "EchoNestUI", targets: ["EchoNestUI"])
    ],
    targets: [
        .target(name: "PlaybackCore"),
        .target(name: "EchoNestUI", dependencies: ["PlaybackCore"]),
        .testTarget(name: "PlaybackCoreTests", dependencies: ["PlaybackCore"]),
        .testTarget(name: "EchoNestUITests", dependencies: ["EchoNestUI"])
    ]
)
