// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LibreTVCore",
    platforms: [.tvOS(.v17), .macOS(.v14), .iOS(.v17)],
    products: [.library(name: "LibreTVCore", targets: ["LibreTVCore"])],
    targets: [
        .target(name: "LibreTVCore"),
        .testTarget(name: "LibreTVCoreTests", dependencies: ["LibreTVCore"]),
    ]
)
