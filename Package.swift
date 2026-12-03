// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "agentic-screens",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "agentic-screens", targets: ["agentic-screens"]),
    ],
    targets: [
        // The private CoreGraphics virtual-display classes, declared for Swift.
        .target(name: "CVirtualDisplay", path: "Sources/CVirtualDisplay"),
        // Pure logic with no window-server dependency: unit-tested.
        .target(name: "AgenticScreensCore", path: "Sources/AgenticScreensCore"),
        .executableTarget(
            name: "agentic-screens",
            dependencies: ["AgenticScreensCore", "CVirtualDisplay"],
            path: "Sources/agentic-screens",
            // AppKit, ScreenCaptureKit and AVFoundation callbacks are main-
            // thread or queue-bound by contract; the core library is Swift 6.
            swiftSettings: [.swiftLanguageMode(.v5)],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("ApplicationServices"),
            ]
        ),
        .testTarget(
            name: "AgenticScreensCoreTests",
            dependencies: ["AgenticScreensCore"],
            path: "Tests/AgenticScreensCoreTests"
        ),
    ]
)
