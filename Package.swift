// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Freefall",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Freefall", targets: ["Freefall"]),
        .library(name: "FreefallCore", targets: ["FreefallCore"]),
    ],
    targets: [
        // Platform-independent: OpenRouter client, tool schema, action parsing, agent loop.
        .target(name: "FreefallCore"),
        // The macOS app: screen capture, input synthesis, hotkey, panel, voice, settings.
        .executableTarget(name: "Freefall", dependencies: ["FreefallCore"]),
        .testTarget(name: "FreefallCoreTests", dependencies: ["FreefallCore"]),
    ]
)
