// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Notifications",
    platforms: [.macOS(.v26)],
    products: [.library(name: "Notifications", targets: ["Notifications"])],
    targets: [
        .target(name: "Notifications"),
        .testTarget(name: "NotificationsTests", dependencies: ["Notifications"]),
    ]
)
