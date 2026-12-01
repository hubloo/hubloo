import SwiftUI

/// A ring with a gap that rotates: the one moving state of the app. It turns at a steady pace and
/// never pulses.
public struct Spinner: View {
    let size: IconSize
    let tint: Color?
    @State private var isTurning = false
    @Environment(\.theme) private var theme

    /// A spinner as large as an icon of the given size, grey unless tinted with a color of the theme.
    public init(size: IconSize = .small, tint: Color? = nil) {
        self.size = size
        self.tint = tint
    }

    public var body: some View {
        Circle()
            .trim(from: 0, to: 0.72)
            .stroke(tint ?? theme.textSecondary, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .rotationEffect(.degrees(isTurning ? 360 : 0))
            // The turn alone loops: the reset when it leaves is not animated, or the loop would
            // carry on, every frame, for a spinner no longer seen.
            .animation(isTurning ? Motion.rotation : nil, value: isTurning)
            .padding(lineWidth)
            .frame(width: size.points, height: size.points)
            .onAppear { isTurning = true }
            // Reset when it leaves, so a lazy list that brings it back starts the turn again
            // rather than showing a frozen ring.
            .onDisappear { isTurning = false }
            .accessibilityLabel("En cours")
    }

    // The ring thickens with its size so it keeps the weight of the symbols beside it.
    private var lineWidth: CGFloat { size.points / 7 }
}

#Preview("Light") {
    HStack(spacing: Spacing.l) {
        ForEach(IconSize.allCases, id: \.self) { Spinner(size: $0) }
    }
    .previewSurface(.light)
}

#Preview("Dark") {
    HStack(spacing: Spacing.l) {
        ForEach(IconSize.allCases, id: \.self) { Spinner(size: $0) }
    }
    .previewSurface(.dark)
}
