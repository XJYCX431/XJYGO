// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "XJYGround",
    platforms: [
        .iOS(.v15),
    ],
    products: [
        .executable(
            name: "XJYGround",
            targets: ["XJYGround"]
        ),
    ],
    targets: [
        .target(
            name: "XJYGround",
            resources: [
                .process("Resources"),
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
