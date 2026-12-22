// swift-tools-version: 6.2
import PackageDescription

/// The screens of the apps, one target per feature. Each reads the Kit store, sends its commands
/// through it, and draws with the components of the design system only.
let features = ["Sidebar", "Tasks", "NewSession", "Onboarding", "SettingsScreen"]

let protobuf = Target.Dependency.product(name: "SwiftProtobuf", package: "swift-protobuf")
let common: [Target.Dependency] = ["DesignSystem", "Kit", protobuf]
// The strings of a screen, in English with their translations, next to its sources.
let strings: [Resource] = [.process("Localizable.xcstrings")]

// The screens of a session, slotted in the window: the chat, its composer and the inspector.
let sessionScreens: [(name: String, dependencies: [Target.Dependency])] = [
    ("Composer", []),
    // The chat draws the cards of show_view with the renderer of the views of the modules.
    ("Chat", ["Composer", "ModuleViews"]),
    ("Inspector", []),
]
let sessionProducts: [Product] = sessionScreens.map { .library(name: $0.name, targets: [$0.name]) }
let sessionTargets: [Target] = sessionScreens.flatMap { screen -> [Target] in
    [
        .target(name: screen.name, dependencies: screen.dependencies + ["FeatureCore"] + common, resources: strings),
        .testTarget(
            name: "\(screen.name)Tests",
            dependencies: [.target(name: screen.name), "FeatureCore", "FeatureTesting"] + screen.dependencies + common,
            // The JSON of the cards the screenshots draw, which the tests read by their path.
            exclude: screen.name == "Chat" ? ["Cards"] : []),
    ]
}

let package = Package(
    name: "Features",
    defaultLocalization: "en",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "FeatureCore", targets: ["FeatureCore"]),
        .library(name: "Shell", targets: ["Shell"]),
        .library(name: "ModuleViews", targets: ["ModuleViews"]),
    ] + features.map { .library(name: $0, targets: [$0]) } + sessionProducts,
    dependencies: [
        .package(path: "../DesignSystem"),
        .package(path: "../Kit"),
        // None of its traits, as Kit: their order changes from one build to the next.
        .package(url: "https://github.com/apple/swift-protobuf.git", from: "1.41.0", traits: []),
    ],
    targets: [
        .target(name: "FeatureCore", dependencies: common, resources: strings),
        .target(name: "FeatureTesting", dependencies: common, path: "Tests/FeatureTesting"),
        .testTarget(name: "FeatureCoreTests", dependencies: ["FeatureCore", "FeatureTesting"] + common),
        .target(
            name: "Shell", dependencies: ["FeatureCore"] + common + features.map { .target(name: $0) },
            resources: strings),
        .testTarget(
            name: "ChatPerformanceTests", dependencies: ["Chat", "Composer", "FeatureCore", "FeatureTesting"] + common),
        .testTarget(
            name: "SidebarPerformanceTests", dependencies: ["Sidebar", "FeatureCore", "FeatureTesting"] + common),
        .testTarget(
            name: "WindowPerformanceTests",
            dependencies: ["Shell", "Chat", "Composer", "Inspector", "ModuleViews", "FeatureCore", "FeatureTesting"]
                + common),
        .testTarget(
            name: "ShellTests",
            dependencies: ["Shell", "Chat", "Composer", "Inspector", "FeatureCore", "FeatureTesting"] + common),
        // The renderer of the views of the modules: it draws what the service sends, and reads no store.
        .target(name: "ModuleViews", dependencies: common, resources: strings),
        .testTarget(name: "ModuleViewsTests", dependencies: ["ModuleViews"] + common),
    ]
        + features.flatMap { feature -> [Target] in
            [
                .target(name: feature, dependencies: ["FeatureCore"] + common, resources: strings),
                .testTarget(
                    name: "\(feature)Tests",
                    dependencies: [.target(name: feature), "FeatureCore", "FeatureTesting"] + common),
            ]
        }
        + sessionTargets
)
