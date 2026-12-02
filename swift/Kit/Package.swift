// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kit",
    defaultLocalization: "en",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "Kit", targets: ["Kit"])],
    dependencies: [
        // The runtime of the code generated in gen/: exactly the version of the protoc-gen-swift
        // that generates it. None of its traits, whose APIs nothing calls: SwiftPM passes the
        // traits enabled in an order that changes from one build to the next, and SwiftProtobuf
        // would be compiled again whole each time it does.
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.41.0", traits: [])
    ],
    targets: [
        .target(
            name: "Kit", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")],
            resources: [.process("Localizable.xcstrings")]),
        // Built in release, the tests check Kit as the optimizer compiles it (make test-kit-release);
        // their own code is compiled as in debug, file by file on every core, which a whole module
        // optimized would take most of the build to do on one.
        .testTarget(
            name: "KitTests",
            dependencies: ["Kit", .product(name: "SwiftProtobuf", package: "swift-protobuf")],
            swiftSettings: [
                .unsafeFlags(["-Onone", "-no-whole-module-optimization"], .when(configuration: .release))
            ]),
    ]
)
