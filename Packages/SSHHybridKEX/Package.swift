// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SSHHybridKEX",
    platforms: [.macOS(.v10_15), .iOS(.v13)],
    products: [.library(name: "SSHHybridKEX", targets: ["SSHHybridKEX"])],
    targets: [
        .target(name: "SSHHybridKEX"),
        .testTarget(name: "SSHHybridKEXTests", dependencies: ["SSHHybridKEX"],
                    exclude: ["Fixtures/generate-vectors.py"],
                    resources: [.copy("Fixtures/vectors.json")]),
    ]
)
