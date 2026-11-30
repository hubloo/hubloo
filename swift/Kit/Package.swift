// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Kit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "Kit", targets: ["Kit"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.41.0")
    ],
    targets: [
        .target(name: "Kit", dependencies: [.product(name: "SwiftProtobuf", package: "swift-protobuf")]),
        .testTarget(
            name: "KitTests",
            dependencies: ["Kit", .product(name: "SwiftProtobuf", package: "swift-protobuf")]),
    ]
)
