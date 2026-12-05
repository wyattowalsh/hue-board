// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ContinuedProcessingHarness",
    targets: [
        .target(name: "BackgroundTasks"),
        .target(name: "Hue_Board", dependencies: ["BackgroundTasks"]),
        .testTarget(name: "ContinuedProcessingTests", dependencies: ["Hue_Board", "BackgroundTasks"])
    ],
    swiftLanguageModes: [.v6]
)
