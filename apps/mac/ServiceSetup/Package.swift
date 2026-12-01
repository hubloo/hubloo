// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ServiceSetup",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [.library(name: "ServiceSetup", targets: ["ServiceSetup"])],
    targets: [
        .target(name: "ServiceSetup", resources: [.process("Localizable.xcstrings")]),
        .testTarget(name: "ServiceSetupTests", dependencies: ["ServiceSetup"]),
    ]
)
