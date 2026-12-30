// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "NomooCLI",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "nomoo", targets: ["NomooCLI"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", exact: "1.8.2"),
    ],
    targets: [
        .executableTarget(
            name: "NomooCLI",
            dependencies: [
                "NomooAutomation",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ],
            path: "Commands"
        ),
        .target(name: "NomooAutomation", path: "Shared"),
    ]
)
