// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "Kit", targets: ["Kit"])],
    dependencies: [
        // The runtime of the code generated in gen/: exactly the version of the protoc-gen-swift
        // that generates it.
        .package(url: "https://github.com/apple/swift-protobuf.git", exact: "1.41.0")
    ],
    targets: [
        .target(name: "Kit", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")]),
        .testTarget(
            name: "KitTests",
            dependencies: ["Kit", .product(name: "SwiftProtobuf", package: "swift-protobuf")]),
    ]
)
