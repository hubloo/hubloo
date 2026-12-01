import SwiftUI

/// SectionLabel is the small grey title of a group of rows: "Sessions" and "Projects" in the
/// search, "Projects" in the folder menu.
public struct SectionLabel: View {
    let title: String

    /// SectionLabel names a group with the given title.
    public init(_ title: String) {
        self.title = title
    }

    public var body: some View {
        Text(title)
            .textStyle(.subtitle, tone: .secondary, weight: .semibold)
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.sm)
            .padding(.top, Spacing.m)
            .padding(.bottom, Spacing.xxs)
            .accessibilityAddTraits(.isHeader)
    }
}
