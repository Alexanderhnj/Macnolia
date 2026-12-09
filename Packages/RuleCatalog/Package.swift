// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RuleCatalog",
    platforms: [.macOS(.v15)],
    products: [.library(name: "RuleCatalog", targets: ["RuleCatalog"])],
    dependencies: [.package(path: "../CleanerCore")],
    targets: [
        .target(name: "RuleCatalog", dependencies: ["CleanerCore"],
                resources: [.copy("Resources/Rules"), .copy("Resources/cache-exceptions.json")]),
        .testTarget(name: "RuleCatalogTests", dependencies: ["RuleCatalog"],
                    resources: [.copy("Fixtures")]),
    ]
)
