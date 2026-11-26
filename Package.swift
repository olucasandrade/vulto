// swift-tools-version: 6.0
import PackageDescription

let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
]

let package = Package(
    name: "Raio",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "RaioCore", targets: ["RaioCore"]),
        .library(name: "RaioAgent", targets: ["RaioAgent"]),
        .library(name: "RaioComplete", targets: ["RaioComplete"]),
        .library(name: "RaioPalette", targets: ["RaioPalette"]),
        .library(name: "RaioSecrets", targets: ["RaioSecrets"]),
    ],
    targets: [
        .target(name: "RaioCore", swiftSettings: strict),
        .target(name: "RaioSecrets", dependencies: ["RaioCore"], swiftSettings: strict),
        .target(name: "RaioPalette", dependencies: ["RaioCore"], swiftSettings: strict),
        .target(name: "RaioComplete", dependencies: ["RaioCore"], swiftSettings: strict),
        .target(
            name: "RaioAgent",
            dependencies: ["RaioCore", "RaioSecrets"],
            swiftSettings: strict
        ),
        .testTarget(name: "RaioCoreTests", dependencies: ["RaioCore"], swiftSettings: strict),
        .testTarget(name: "RaioSecretsTests", dependencies: ["RaioSecrets"], swiftSettings: strict),
        .testTarget(name: "RaioPaletteTests", dependencies: ["RaioPalette"], swiftSettings: strict),
        .testTarget(name: "RaioCompleteTests", dependencies: ["RaioComplete"], swiftSettings: strict),
        .testTarget(name: "RaioAgentTests", dependencies: ["RaioAgent"], swiftSettings: strict),
    ]
)
