// swift-tools-version: 6.0
import PackageDescription

var packageDependencies: [Package.Dependency] = []
var terminalKitTargetDependencies: [Target.Dependency] = []

#if !os(Linux)
packageDependencies.append(
    .package(url: "https://github.com/migueldeicaza/SwiftTerm", from: "1.13.0")
)
terminalKitTargetDependencies.append(
    .product(name: "SwiftTerm", package: "SwiftTerm")
)
#endif

let package = Package(
    name: "TerminalKit",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(name: "TerminalKit", targets: ["TerminalKit"])
    ],
    dependencies: packageDependencies,
    targets: [
        .target(
            name: "TerminalKit",
            dependencies: terminalKitTargetDependencies
        ),
        .testTarget(
            name: "TerminalKitTests",
            dependencies: ["TerminalKit"]
        )
    ]
)
