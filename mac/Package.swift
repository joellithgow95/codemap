// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CodeMap",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "CodeMapCore", targets: ["CodeMapCore"]),
        .library(name: "CodeMapData", targets: ["CodeMapData"]),
        .library(name: "CodeMapScene", targets: ["CodeMapScene"]),
        .executable(name: "CodeMapApp", targets: ["CodeMapApp"]),
        .executable(name: "codemap", targets: ["codemap-cli"]),
    ],
    dependencies: [
        .package(url: "https://github.com/joellithgow95/joellithgow-design-system.git", branch: "main"),
    ],
    targets: [
        .target(
            name: "CodeMapCore"
        ),
        .target(
            name: "CodeMapData",
            dependencies: ["CodeMapCore"]
        ),
        .target(
            name: "CodeMapScene",
            dependencies: ["CodeMapCore"]
        ),
        .executableTarget(
            name: "CodeMapApp",
            dependencies: [
                "CodeMapCore",
                "CodeMapData",
                "CodeMapScene",
                .product(name: "JRLDesktop", package: "joellithgow-design-system"),
            ]
        ),
        .executableTarget(
            name: "codemap-cli"
        ),
        .testTarget(
            name: "CodeMapCoreTests",
            dependencies: ["CodeMapCore"]
        ),
        .testTarget(
            name: "CodeMapDataTests",
            dependencies: ["CodeMapCore", "CodeMapData"]
        ),
    ]
)
