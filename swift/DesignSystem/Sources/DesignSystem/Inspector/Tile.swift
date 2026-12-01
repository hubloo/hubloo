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

/// A labelled value on a line shared with others, such as the context of a session: "Context",
/// a thin bar and 42 %, then "Duration 12 min". The label is grey and small, the value stands out, and
/// the bar, drawn when a fraction is given, takes what the line leaves.
public struct InlineTile: View {
    let label: String
    let value: String
    let fraction: Double?
    let tint: Color?

    /// A labelled value of the given label and value, its unit after it, with a bar filled to the
    /// fraction when given, in the accent unless tinted.
    public init(_ label: String, value: String, unit: String? = nil, fraction: Double? = nil, tint: Color? = nil) {
        self.label = label
        self.value = unit.map { "\(value) \($0)" } ?? value
        self.fraction = fraction
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            Text(label).textStyle(.subtitle).fixedSize()
            if let fraction {
                ProgressBar(fraction: fraction, tint: tint).frame(minWidth: Size.barMinimum)
            }
            Text(value).textStyle(.heading, tone: .primary, weight: .semibold).monospacedDigit().fixedSize()
        }
        .lineLimit(1)
        .frame(height: Size.progressRow)
        .accessibilityElement(children: .combine)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private struct TilePreview: View {
    var body: some View {
        VStack(spacing: Spacing.m) {
            tiles
            HStack(spacing: Spacing.s) {
                InlineTile("Context", value: "42%", fraction: 0.42)
                InlineTile("Duration", value: "12", unit: "min")
            }
        }
    }

    private var tiles: some View {
        HStack(spacing: Spacing.xs) {
            Tile("Context", value: "42", unit: "%", fraction: 0.42)
            Tile("Duration", value: "12", unit: "min")
            Tile("Cost", value: "0.84", unit: "$")
        }
    }
}

#Preview("Light") { TilePreview().previewSurface(.light) }

#Preview("Dark") { TilePreview().previewSurface(.dark) }
// swiftlint:enable design_system_text
