// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RouteMenu",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "RouteMenu", resources: [.copy("Resources")]),
        .testTarget(name: "RouteMenuTests", dependencies: ["RouteMenu"])
    ]
)
