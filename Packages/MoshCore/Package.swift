// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MoshCore",
    platforms: [
        .iOS(.v26),
        .macOS(.v26),
    ],
    products: [
        .library(name: "MoshCoreBridge", targets: ["MoshCoreBridge"]),
    ],
    targets: [
        .binaryTarget(
            name: "mosh",
            url: "https://github.com/blinksh/mosh-apple/releases/download/v1.4.0+blink-18.4.5/mosh.xcframework.zip",
            checksum: "d6dce7664ecce1b15931d6b0b8aaf3b1cacebe390669df960fe47318cb0dda05"
        ),
        .binaryTarget(
            name: "Protobuf_C_",
            // blinksh/protobuf-apple v3.21.1, iOS device, iOS simulator and macOS slices, with the
            // dangling macOS header links removed so Xcode 27.3 can extract a zip of the same files.
            // The magrathean-uk/protobuf-apple release this used to fetch is not reachable.
            path: "Protobuf_C_.xcframework"
        ),
        .target(
            name: "MoshCoreBridge",
            dependencies: [
                "mosh",
                "Protobuf_C_",
            ],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedLibrary("z"),
            ]
        ),
    ]
)
