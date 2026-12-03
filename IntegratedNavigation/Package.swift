// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "IntegratedNavigation",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [.library(name: "NavigationLabCore", targets: ["NavigationLabCore"])],
    dependencies: [.package(path: "../Core")],
    targets: [
        .target(name: "NavigationLabCore", dependencies: [.product(name: "JakeCore", package: "Core")]),
        .testTarget(name: "NavigationLabCoreTests", dependencies: ["NavigationLabCore", .product(name: "JakeCore", package: "Core")])
    ]
)
