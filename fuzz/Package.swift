// swift-tools-version: 6.4
//
// Fuzz-only package for Termex parser code. It never ships; nothing in the app depends on it.
//
// Product sources are compiled unchanged through symlinks under Sources/ (SwiftPM refuses paths outside the
// package root), so NIOSSH, SSHHybridKEX and the OpenSSH key parser are built here with the same files as
// in the app but with:
//   - -enable-testing, so the harnesses can `@testable import NIOSSH` (SSHPacketParser, SSHMessage are internal),
//   - a fuzz-only module named `CryptoKit` (Sources/CryptoKit) re-exporting swift-crypto, so the Apple-only
//     `#if canImport(CryptoKit)` hybrid ML-KEM-768 + X25519 code compiles on Linux.
// Build with hostman-build.sh (adds -sanitize=fuzzer,address to every Swift module and C target).
import PackageDescription

let harnessSettings: [SwiftSetting] = [.unsafeFlags(["-parse-as-library"])]
let testableSettings: [SwiftSetting] = [.unsafeFlags(["-enable-testing"])]

let nio: [Target.Dependency] = [
    .product(name: "NIOCore", package: "swift-nio"),
    .product(name: "NIOEmbedded", package: "swift-nio"),
    .product(name: "NIOFoundationCompat", package: "swift-nio"),
]

func harness(_ name: String, _ deps: [Target.Dependency] = []) -> Target {
    .executableTarget(name: name, dependencies: deps, swiftSettings: harnessSettings)
}

let package = Package(
    name: "TermexFuzz",
    products: [
        .executable(name: "ssh-packet", targets: ["ssh-packet"]),
        .executable(name: "ssh-message", targets: ["ssh-message"]),
        .executable(name: "ssh-kex", targets: ["ssh-kex"]),
        .executable(name: "ssh-hybrid-kex", targets: ["ssh-hybrid-kex"]),
        .executable(name: "openssh-key", targets: ["openssh-key"]),
        .executable(name: "terminal-utf8", targets: ["terminal-utf8"]),
        .executable(name: "terminal-osc7", targets: ["terminal-osc7"]),
        .executable(name: "seedgen", targets: ["seedgen"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.106.1"),
        .package(url: "https://github.com/apple/swift-crypto", from: "5.4.0"),
        .package(url: "https://github.com/apple/swift-atomics.git", from: "1.3.1"),
        .package(path: "../Packages/TerminalKit"),
    ],
    targets: [
        // Fuzz-only shim: lets `import CryptoKit` resolve to swift-crypto on Linux.
        .target(
            name: "CryptoKit",
            dependencies: [.product(name: "Crypto", package: "swift-crypto")],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
        // Unchanged product sources (symlinks into Packages/).
        .target(
            name: "SSHHybridKEX",
            dependencies: ["CryptoKit"],
            swiftSettings: [.swiftLanguageMode(.v6)] + testableSettings
        ),
        .target(
            name: "NIOSSH",
            dependencies: [
                "CryptoKit", "SSHHybridKEX",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOConcurrencyHelpers", package: "swift-nio"),
                .product(name: "NIOFoundationCompat", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
                .product(name: "Atomics", package: "swift-atomics"),
            ],
            exclude: ["Docs.docc"],
            // The fork keeps the language mode of its own project.
            swiftSettings: [.swiftLanguageMode(.v5)] + testableSettings
        ),
        .target(
            name: "CBcrypt",
            path: "Sources/CBcrypt",
            publicHeadersPath: "include",
            cSettings: [.unsafeFlags(["-fsanitize=fuzzer-no-link,address", "-O1", "-g"])]
        ),
        .target(
            name: "SSHKeyParse",
            dependencies: [
                "NIOSSH", "CBcrypt",
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
                .product(name: "CryptoExtras", package: "swift-crypto"),
            ],
            swiftSettings: [.swiftLanguageMode(.v6)] + testableSettings
        ),

        // Harnesses.
        harness("ssh-packet", ["NIOSSH"] + nio),
        harness("ssh-message", ["NIOSSH"] + nio),
        harness("ssh-kex", ["NIOSSH", "SSHHybridKEX"] + nio),
        harness("ssh-hybrid-kex", ["SSHHybridKEX", .product(name: "Crypto", package: "swift-crypto")]),
        harness("openssh-key", ["SSHKeyParse", "NIOSSH"] + nio),
        harness("terminal-utf8", [.product(name: "TerminalKit", package: "TerminalKit")]),
        harness("terminal-osc7", [.product(name: "TerminalKit", package: "TerminalKit")]),

        // Not a fuzz target: writes the synthesised seeds that need real ML-KEM keys.
        .executableTarget(
            name: "seedgen",
            dependencies: ["SSHHybridKEX"],
            swiftSettings: [.swiftLanguageMode(.v6)]
        ),
    ]
)
