// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ConfigKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26)
    ],
    products: [
        .library(name: "ConfigKit", targets: ["ConfigKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/xxlabaza/SshConfig.git", from: "1.0.1")
    ],
    targets: [
        .target(
            name: "ConfigKit",
            dependencies: [
                .product(name: "SshConfig", package: "SshConfig")
            ]
        ),
        .testTarget(
            name: "ConfigKitTests",
            dependencies: ["ConfigKit"]
        )
    ]
)
