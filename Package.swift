// swift-tools-version: 6.0
import PackageDescription

let strict: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
]

let package = Package(
    name: "Vulto",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "VultoCore", targets: ["VultoCore"]),
        .library(name: "VultoAgent", targets: ["VultoAgent"]),
        .library(name: "VultoComplete", targets: ["VultoComplete"]),
        .library(name: "VultoPalette", targets: ["VultoPalette"]),
        .library(name: "VultoSecrets", targets: ["VultoSecrets"]),
    ],
    targets: [
        .target(name: "VultoCore", swiftSettings: strict),
        .target(name: "VultoSecrets", dependencies: ["VultoCore"], swiftSettings: strict),
        .target(name: "VultoPalette", dependencies: ["VultoCore"], swiftSettings: strict),
        .target(name: "VultoComplete", dependencies: ["VultoCore"], swiftSettings: strict),
        .target(
            name: "VultoAgent",
            dependencies: ["VultoCore", "VultoSecrets"],
            swiftSettings: strict
        ),
        .testTarget(name: "VultoCoreTests", dependencies: ["VultoCore"], swiftSettings: strict),
        .testTarget(name: "VultoSecretsTests", dependencies: ["VultoSecrets"], swiftSettings: strict),
        .testTarget(name: "VultoPaletteTests", dependencies: ["VultoPalette"], swiftSettings: strict),
        .testTarget(name: "VultoCompleteTests", dependencies: ["VultoComplete"], swiftSettings: strict),
        .testTarget(name: "VultoAgentTests", dependencies: ["VultoAgent"], swiftSettings: strict),
    ]
)
