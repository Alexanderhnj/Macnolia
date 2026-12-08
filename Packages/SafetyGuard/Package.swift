// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SafetyGuard",
    platforms: [.macOS(.v26)],
    products: [.library(name: "SafetyGuard", targets: ["SafetyGuard"])],
    targets: [
        .target(name: "SafetyGuard"),
        .testTarget(name: "SafetyGuardTests", dependencies: ["SafetyGuard"]),
    ]
)
