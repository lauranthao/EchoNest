// swift-tools-version: 5.9
import PackageDescription
let package = Package(
    name: "SodaCommercialCore",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "PlaybackCore", targets: ["PlaybackCore"]),
        .library(name: "SodaAppUI", targets: ["SodaAppUI"])
    ],
    targets: [
        .target(name: "PlaybackCore"),
        .target(name: "SodaAppUI", dependencies: ["PlaybackCore"]),
        .testTarget(name: "PlaybackCoreTests", dependencies: ["PlaybackCore"]),
        .testTarget(name: "SodaAppUITests", dependencies: ["SodaAppUI"])
    ]
)
