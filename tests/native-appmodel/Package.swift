// swift-tools-version: 6.2
import PackageDescription

// Keep authored app, adapter and test sources warning-free. SwiftPM 6.2.3's
// generated XCTest discovery target has its own actor-isolation diagnostics;
// do not promote those generated warnings with a package-wide compiler flag.
let strictSettings: [SwiftSetting] = [
    .unsafeFlags(["-warnings-as-errors", "-strict-concurrency=complete"])
]

let package = Package(
    name: "HueModelHarness",
    dependencies: [.package(path: "product/ios/Packages/HueBoardKit")],
    targets: [
        .target(name: "CryptoKit", swiftSettings: strictSettings),
        .target(name: "Hue_Board", dependencies: [
            "CryptoKit",
            .product(name: "HueBoardKit", package: "HueBoardKit"),
            .product(name: "HueBoardNativeCore", package: "HueBoardKit"),
            .product(name: "HueBoardAppleEngine", package: "HueBoardKit")
        ], swiftSettings: strictSettings),
        .testTarget(name: "HueModelTests", dependencies: ["Hue_Board"], swiftSettings: strictSettings)
    ],
    swiftLanguageModes: [.v6]
)
