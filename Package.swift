// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "LightScreen",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "LightScreen", targets: ["LightScreen"])],
    targets: [
        .executableTarget(name: "LightScreen"),
        .testTarget(name: "LightScreenTests", dependencies: ["LightScreen"])
    ]
)
