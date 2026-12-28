// swift-tools-version:6.4

import PackageDescription

#if os(Linux) || os(Windows)
// Termex patch: file by file, because the tests need the two files in these folders that also build here:
// Apple/SelectionHandleGeometry.swift and iOS/iOSTextStorage.swift.
let platformExcludes = [
    "Mac",
    "Apple/AppleTerminalView.swift",
    "Apple/ArabicShapingData.swift",
    "Apple/BellStyle.swift",
    "Apple/BidiMirroringData.swift",
    "Apple/BlockElementRenderer.swift",
    "Apple/BoxDrawingRenderer.swift",
    "Apple/CaretView.swift",
    "Apple/ColorBridge.swift",
    "Apple/Extensions.swift",
    "Apple/Metal",
    "Apple/PowerlineRenderer.swift",
    "Apple/TerminalBidi.swift",
    "Apple/TerminalProgressBarView.swift",
    "Apple/TerminalViewDelegate.swift",
    "iOS/SwiftUITerminalView.swift",
    "iOS/iOSAccessoryView.swift",
    "iOS/iOSCaretView.swift",
    "iOS/iOSDoubleButton.swift",
    "iOS/iOSExtensions.swift",
    "iOS/iOSKeyboardView.swift",
    "iOS/iOSTerminalView.swift",
    "iOS/iOSTextInput.swift",
]
#else
let platformExcludes: [String] = []
#endif

let buildInfoTargets: [Target] = [
    .executableTarget(
        name: "SwiftTermBuildInfoGenerator",
        path: "Sources/SwiftTermBuildInfoGenerator"
    ),
    .plugin(
        name: "SwiftTermBuildInfoPlugin",
        capability: .buildTool(),
        dependencies: ["SwiftTermBuildInfoGenerator"]
    )
]

#if os(Windows)
let products: [Product] = [
    .library(
        name: "SwiftTerm",
        targets: ["SwiftTerm"]
    ),
]

let targets: [Target] = [
    .target(
        name: "SwiftTerm",
        dependencies: [],
        path: "Sources/SwiftTerm",
        exclude: platformExcludes + ["Mac/README.md"],
        plugins: [.plugin(name: "SwiftTermBuildInfoPlugin")]
//        swiftSettings: [
//            .unsafeFlags(["-enforce-exclusivity=none"])
//        ]
    ),
    .testTarget(
        name: "SwiftTermTests",
        dependencies: ["SwiftTerm"],
        path: "Tests/SwiftTermTests",
        resources: [
            .copy("Fixtures/xterm-ghostty.infocmp"),
            .copy("Fixtures/swifterm-terminfo.infocmp")
        ]
    )
] + buildInfoTargets
#else
let products: [Product] = [
    .library(
        name: "SwiftTerm",
        targets: ["SwiftTerm"]
    ),
]

let targets: [Target] = [
    .target(
        name: "SwiftTerm",
        //
        // We can not use Swift Subprocess, because there is no way of configuring the child process to
        // be a controlling terminal, as it is posix-spawn based.
//        dependencies: [
//            .product(name: "Subprocess", package: "swift-subprocess", condition: .when(platforms: [.macOS, .linux]))
//        ],
        path: "Sources/SwiftTerm",
        exclude: platformExcludes + ["Mac/README.md"],
        resources: [
            .process("Apple/Metal/Shaders.metal")
        ],
        plugins: [.plugin(name: "SwiftTermBuildInfoPlugin")]
//        swiftSettings: [
//            .unsafeFlags(["-enforce-exclusivity=none"])
//        ]
    ),
    .testTarget(
        name: "SwiftTermTests",
        dependencies: ["SwiftTerm"],
        path: "Tests/SwiftTermTests",
        resources: [
            .copy("Fixtures/xterm-ghostty.infocmp"),
            .copy("Fixtures/swifterm-terminfo.infocmp")
        ]
    )
] + buildInfoTargets
#endif

let package = Package(
    name: "SwiftTerm",
    platforms: [
        .iOS(.v14),
        .macOS(.v13),
        .tvOS(.v13),
        .visionOS(.v1)
    ],
    products: products,
    targets: targets,
    swiftLanguageModes: [.v5]
)
