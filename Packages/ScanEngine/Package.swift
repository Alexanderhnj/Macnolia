// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ScanEngine",
    platforms: [.macOS(.v26)],
    products: [.library(name: "ScanEngine", targets: ["ScanEngine"])],
    dependencies: [
        .package(path: "../CleanerCore"),
        .package(path: "../RuleCatalog"),
        .package(path: "../SafetyGuard"),
    ],
    targets: [
        .target(name: "ScanEngine", dependencies: ["CleanerCore", "RuleCatalog", "SafetyGuard"]),
        .testTarget(name: "ScanEngineTests", dependencies: ["ScanEngine"]),
    ]
)
