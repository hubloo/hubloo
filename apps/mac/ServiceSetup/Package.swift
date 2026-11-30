// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ServiceSetup",
    platforms: [.macOS(.v26)],
    products: [.library(name: "ServiceSetup", targets: ["ServiceSetup"])],
    targets: [
        .target(name: "ServiceSetup"),
        .testTarget(name: "ServiceSetupTests", dependencies: ["ServiceSetup"]),
    ]
)
