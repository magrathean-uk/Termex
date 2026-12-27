// swift-tools-version: 6.4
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
    targets: [
        .target(
            name: "ConfigKit"
        ),
        .testTarget(
            name: "ConfigKitTests",
            dependencies: ["ConfigKit"]
        )
    ]
)
