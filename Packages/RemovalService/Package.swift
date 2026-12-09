// swift-tools-version: 6.2
import PackageDescription

/// The only package that removes anything. Every other package and the app only scan, plan and
/// show; the no-removal test keeps removal APIs out of everything but Executor.swift here.
let package = Package(
    name: "RemovalService",
    platforms: [.macOS(.v15)],
    products: [.library(name: "RemovalService", targets: ["RemovalService"])],
    dependencies: [
        .package(path: "../CleanerCore"),
        .package(path: "../RuleCatalog"),
        .package(path: "../SafetyGuard"),
    ],
    targets: [
        .target(name: "RemovalService", dependencies: ["CleanerCore", "RuleCatalog", "SafetyGuard"]),
        .testTarget(name: "RemovalServiceTests", dependencies: ["RemovalService"]),
    ]
)
