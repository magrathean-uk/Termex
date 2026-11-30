// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SSHCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v26)
    ],
    products: [
        .library(name: "SSHCore", targets: ["SSHCore"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.103.0"),
        .package(path: "../swift-nio-ssh"),
        .package(url: "https://github.com/apple/swift-crypto", from: "5.0.0"),
        .package(path: "../AgentKit")
    ],
    targets: [
        .target(
            name: "CBcrypt",
            publicHeadersPath: "include"
        ),
        .target(
            name: "SSHCore",
            dependencies: [
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "AgentKit", package: "AgentKit"),
                "CBcrypt"
            ]
        ),
        .testTarget(
            name: "SSHCoreTests",
            dependencies: [
                "SSHCore",
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "AgentKit", package: "AgentKit")
            ]
        )
    ]
)
