import SwiftUI

/// The first line of the inspector, without labels: the context of the session as a bar and a
/// percentage.
public struct ContextStrip: View {
    let fraction: Double

    /// The strip of the given used fraction of the context.
    public init(fraction: Double) {
        self.fraction = fraction
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            ProgressBar(fraction: fraction)
            Text(Format.percent(fraction)).textStyle(.heading).fixedSize()
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .surface(.card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.context(fraction: fraction))
    }
}

#Preview("Light") {
    ContextStrip(fraction: 0.42)
        .previewSurface(.light, on: .background)
}

#Preview("Dark") {
    ContextStrip(fraction: 0.42)
        .previewSurface(.dark, on: .background)
}
