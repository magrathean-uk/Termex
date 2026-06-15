// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "AgentKit",
    platforms: [
        .iOS(.v26),
        .macOS(.v26)
    ],
    products: [
        .library(name: "AgentKit", targets: ["AgentKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.97.1"),
        .package(url: "https://github.com/apple/swift-crypto", from: "4.3.1")
    ],
    targets: [
        .target(
            name: "AgentKit",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "_CryptoExtras", package: "swift-crypto")
            ]
        ),
        .testTarget(
            name: "AgentKitTests",
            dependencies: [
                "AgentKit",
                .product(name: "NIOEmbedded", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto")
            ]
        )
    ]
)
