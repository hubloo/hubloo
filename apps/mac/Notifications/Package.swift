// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Notifications",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [.library(name: "Notifications", targets: ["Notifications"])],
    targets: [
        .target(name: "Notifications", resources: [.process("Localizable.xcstrings")]),
        .testTarget(name: "NotificationsTests", dependencies: ["Notifications"]),
    ]
)
