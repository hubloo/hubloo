import SwiftUI

/// A titled block of the inspector: a card with a heading, an optional grey accessory on the right
/// of the title (a reset date, a link), and its rows. A block with nothing to show is not built.
///
/// It is not named `Section` so it never shadows the section of SwiftUI lists in the app.
public struct InspectorSection<Content: View, Accessory: View>: View {
    let title: String?
    let content: Content
    let accessory: Accessory

    /// A block with a title, its content and any accessory beside the title.
    public init(
        _ title: String?, @ViewBuilder content: () -> Content, @ViewBuilder accessory: () -> Accessory
    ) {
        self.title = title
        self.content = content()
        self.accessory = accessory()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let title {
                HStack(alignment: .firstTextBaseline, spacing: Spacing.s) {
                    Text(title).textStyle(.heading).accessibilityAddTraits(.isHeader)
                    Spacer(minLength: Spacing.s)
                    accessory.textStyle(.subtitle)
                }
            }
            VStack(alignment: .leading, spacing: 0) {
                content
            }
        }
        .padding(Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.card)
        .accessibilityElement(children: .contain)
    }
}

extension InspectorSection where Accessory == Text? {
    /// A block with a title, a grey detail on the right of the title, and its content.
    public init(_ title: String?, detail: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title, content: content) {
            detail.map { Text($0) }
        }
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct InspectorSectionPreview: View {
    var body: some View {
        VStack(spacing: Spacing.s) {
            InspectorSection("Git") {
                Row("feat/auth-middleware", symbol: .branch, value: "↑3", mono: true)
                Row("Auth in a middleware", symbol: .pullRequest, value: "#142")
            }
            InspectorSection("GitHub Actions") {
                Row("e2e", value: "2 min") { StatusIcon(.failed, size: .medium) }
            } accessory: {
                ExternalLinkButton {}
            }
        }
    }
}

#Preview("Light") { InspectorSectionPreview().previewSurface(.light, on: .background) }

#Preview("Dark") { InspectorSectionPreview().previewSurface(.dark, on: .background) }
// swiftlint:enable design_system_text
