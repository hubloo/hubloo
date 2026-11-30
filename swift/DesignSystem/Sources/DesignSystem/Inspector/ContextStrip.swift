import SwiftUI

/// The first line of the inspector, without labels: the context of the session as a bar and a
/// percentage, a separator, and the duration of the session to the minute.
public struct ContextStrip: View {
    let fraction: Double
    let duration: TimeInterval?
    @Environment(\.theme) private var theme

    /// The strip of the given used fraction of the context and duration; the duration is left out
    /// when unknown.
    public init(fraction: Double, duration: TimeInterval?) {
        self.fraction = fraction
        self.duration = duration
    }

    public var body: some View {
        HStack(spacing: Spacing.s) {
            ProgressBar(fraction: fraction)
            Text(Format.percent(fraction)).textStyle(.heading).fixedSize()
            if let duration {
                Rectangle()
                    .fill(theme.separator)
                    .frame(width: Spacing.hairline, height: Size.divider)
                Text(Format.minutes(duration)).textStyle(.heading).fixedSize()
            }
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.s)
        .surface(.card)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.context(fraction: fraction, duration: duration))
    }
}

#Preview("Light") {
    ContextStrip(fraction: 0.42, duration: 725)
        .previewSurface(.light, on: .background)
}

#Preview("Dark") {
    ContextStrip(fraction: 0.42, duration: 725)
        .previewSurface(.dark, on: .background)
}
