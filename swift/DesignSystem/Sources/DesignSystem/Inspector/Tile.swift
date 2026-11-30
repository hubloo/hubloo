import SwiftUI

/// A small grey tile: a grey label, a value with an optional grey unit, and an optional thin bar.
public struct Tile: View {
    let label: String
    let value: String
    let unit: String?
    let fraction: Double?

    /// A tile of the given label and value; the bar shows only when a fraction is given.
    public init(_ label: String, value: String, unit: String? = nil, fraction: Double? = nil) {
        self.label = label
        self.value = value
        self.unit = unit
        self.fraction = fraction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            Text(label).textStyle(.subtitle).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: Spacing.xxxs) {
                Text(value).textStyle(.text, tone: .primary, weight: .bold)
                if let unit {
                    Text(unit).textStyle(.subtitle)
                }
            }
            if let fraction {
                ProgressBar(fraction: fraction)
            }
        }
        .padding(Spacing.s)
        .frame(maxWidth: .infinity, alignment: .leading)
        .surface(.group)
        .clipShape(.rect(cornerRadius: Radius.small))
        .accessibilityElement(children: .combine)
    }
}

private struct TilePreview: View {
    var body: some View {
        HStack(spacing: Spacing.xs) {
            Tile("Contexte", value: "42", unit: "%", fraction: 0.42)
            Tile("Durée", value: "12", unit: "min")
            Tile("Coût", value: "0,84", unit: "$")
        }
    }
}

#Preview("Light") { TilePreview().previewSurface(.light) }

#Preview("Dark") { TilePreview().previewSurface(.dark) }
