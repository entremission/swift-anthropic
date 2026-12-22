// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "Chat",
    platforms: [.macOS(.v26)],
    dependencies: [.package(name: "swift-anthropic", path: "../..")],
    targets: [
        .executableTarget(name: "Chat", dependencies: [.product(name: "Anthropic", package: "swift-anthropic")])
    ]
)
