// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "TerminalKit",
    platforms: [
        .iOS(.v16),
        .macOS(.v13)
    ],
    products: [
        .library(name: "TerminalKit", targets: ["TerminalKit"])
    ],
    dependencies: [
        .package(url: "https://github.com/migueldeicaza/SwiftTerm", revision: "7f7541ae0c0ab9835b964f0d4c913bc3ce68833b")
    ],
    targets: [
        .target(
            name: "TerminalKit",
            dependencies: [
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ]
        )
    ]
)
