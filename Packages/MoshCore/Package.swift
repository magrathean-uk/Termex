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
            // blinksh/protobuf-apple v3.21.1 with four dangling symlinks removed, which Xcode 27.3 refuses to
            // extract; every regular file is unchanged. Release notes: magrathean-uk/protobuf-apple.
            url: "https://github.com/magrathean-uk/protobuf-apple/releases/download/v3.21.1-magrathean.1/Protobuf_C_-static.xcframework.zip",
            checksum: "92cd8f726bccc3f837eb9fb2a0ae215c5cfcc67673c01768b7f557dfaa39b493"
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
