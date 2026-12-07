// swift-tools-version: 6.2
import PackageDescription

// The string catalogs of the design system: its own, and a table for each element of the cards,
// so the elements built side by side never edit one catalog (docs/conventions/swift-style.md).
let cardElements = [
    "Image", "Compare", "Recording", "FilePreview", "View", "Metrics", "Chart", "Table", "Diagram", "CodeTour",
    "Diff", "Timeline", "Approval", "Choice", "Form", "Annotation", "Deck", "Summary", "Open",
]
let catalogs = ["Localizable"] + cardElements.map { "Card\($0)" }

let package = Package(
    name: "DesignSystem",
    defaultLocalization: "en",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [.library(name: "DesignSystem", targets: ["DesignSystem"])],
    targets: [
        .target(name: "DesignSystem", resources: catalogs.map { .process("\($0).xcstrings") }),
        .testTarget(name: "DesignSystemTests", dependencies: ["DesignSystem"]),
    ]
)
