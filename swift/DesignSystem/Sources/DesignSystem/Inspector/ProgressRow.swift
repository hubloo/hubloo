import SwiftUI

/// A thin bar filled to a fraction, on a track of separator color.
public struct ProgressBar: View {
    let fraction: Double
    let tint: Color?
    @Environment(\.theme) private var theme

    /// A bar filled to the given fraction, in the accent unless tinted.
    public init(fraction: Double, tint: Color? = nil) {
        self.fraction = fraction
        self.tint = tint
    }

    public var body: some View {
        Capsule()
            .fill(theme.separator)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(tint ?? theme.accent)
                        .frame(width: proxy.size.width * Format.clampedFraction(fraction))
                }
            }
            .frame(height: Size.bar)
            .clipShape(.capsule)
            .accessibilityValue(Format.percent(fraction))
    }
}

/// A row of the limits: a name, a thin bar, and the grey percentage.
public struct ProgressRow: View {
    let label: String
    let fraction: Double
    let value: String?
    let tint: Color?

    /// The row of the given label, filled to the given fraction, with the value already written on
    /// the right; the percentage of the fraction when no value is given. The bar is in the accent
    /// unless tinted with a color of the theme.
    public init(_ label: String, fraction: Double, value: String? = nil, tint: Color? = nil) {
        self.label = label
        self.fraction = fraction
        self.value = value
        self.tint = tint
    }

    /// The text right of the bar: the given value, else the percentage of the fraction.
    var valueText: String { value ?? Format.percent(fraction) }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Text(label)
                .textStyle(.heading, tone: .primary, weight: .regular)
                .lineLimit(1)
                .frame(width: Size.labelColumn, alignment: .leading)
            ProgressBar(fraction: fraction, tint: tint)
            Text(valueText)
                .textStyle(.subtitle)
                .lineLimit(1)
                .frame(width: Size.valueColumn, alignment: .trailing)
        }
        .frame(height: Size.progressRow)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
#Preview("Light") {
    VStack(spacing: 0) {
        ProgressRow("Week", fraction: 0.38)
        ProgressRow("Fable", fraction: 0.71)
        ProgressRow("Sonnet", fraction: 0.12)
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    VStack(spacing: 0) {
        ProgressRow("Week", fraction: 0.38)
        ProgressRow("Fable", fraction: 0.71)
        ProgressRow("Sonnet", fraction: 0.12)
    }
    .previewSurface(.dark)
}
// swiftlint:enable design_system_text
