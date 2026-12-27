// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "SodaCommercialCore", platforms: [.iOS(.v16), .macOS(.v13)], products: [.library(name: "PlaybackCore", targets: ["PlaybackCore"])], targets: [.target(name: "PlaybackCore"), .testTarget(name: "PlaybackCoreTests", dependencies: ["PlaybackCore"])])
