// swift-tools-version: 6.2

import PackageDescription

let settings: [SwiftSetting] = [
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "swift-anthropic",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "Anthropic", targets: ["Anthropic"]),
    ],
    targets: [
        .target(name: "Anthropic", swiftSettings: settings),
        .testTarget(
            name: "AnthropicTests",
            dependencies: ["Anthropic"],
            resources: [.copy("Fixtures")],
            swiftSettings: settings
        ),
    ]
)
