// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MangarPluginKit",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "MangarPluginSDK", targets: ["MangarPluginSDK"]),
        .library(name: "MangarPluginUI", targets: ["MangarPluginUI"]),
        .library(name: "GrayscalePluginUI", targets: ["GrayscalePluginUI"]),
        .library(name: "GrayscalePlugin", targets: ["GrayscalePlugin"]),
        .executable(name: "mangar-plugin-demo", targets: ["PluginDemo"]),
        .executable(name: "mangar-plugin-benchmark", targets: ["PluginBenchmark"])
    ],
    targets: [
        .target(name: "MangarImagePrimitives"),
        .target(name: "MangarPluginSDK", dependencies: ["MangarImagePrimitives"]),
        .target(name: "MangarPluginUI", dependencies: ["MangarPluginSDK"]),
        .target(name: "GrayscalePluginUI", dependencies: ["MangarPluginUI", "GrayscalePlugin"]),
        .target(name: "GrayscalePlugin", dependencies: ["MangarPluginSDK"]),
        .executableTarget(name: "PluginDemo", dependencies: ["MangarPluginSDK", "GrayscalePlugin"]),
        .executableTarget(name: "PluginBenchmark", dependencies: ["MangarPluginSDK", "GrayscalePlugin"]),
        .testTarget(name: "GrayscalePluginTests", dependencies: ["MangarPluginSDK", "GrayscalePlugin"])
    ]
)
