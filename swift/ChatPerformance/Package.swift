// swift-tools-version: 6.2
import PackageDescription

/// The performance tests of the chat, apart from the Features package: built in release, they
/// compile the chat and what it needs, not every screen and test of the apps.
let features = "Features"

let package = Package(
    name: "ChatPerformance",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../DesignSystem"),
        .package(path: "../Kit"),
        .package(path: "../Features"),
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.41.0"),
    ],
    targets: [
        .testTarget(
            name: "ChatPerformanceTests",
            dependencies: [
                "DesignSystem", "Kit",
                .product(name: "Chat", package: features),
                .product(name: "Composer", package: features),
                .product(name: "FeatureCore", package: features),
                .product(name: "FeatureTesting", package: features),
                .product(name: "SwiftProtobuf", package: "swift-protobuf"),
            ])
    ]
)
