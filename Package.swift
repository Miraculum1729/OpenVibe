// swift-tools-version: 5.9

import PackageDescription

let package = Package(
    name: "OpenVibe",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "OpenVibeMac", targets: ["OpenVibeMac"])
    ],
    dependencies: [],
    targets: [
        .executableTarget(
            name: "OpenVibeMac",
            path: "apps/mac/Sources/OpenVibeMac",
            resources: [
                .process("Resources")
            ]
        )
    ]
)
