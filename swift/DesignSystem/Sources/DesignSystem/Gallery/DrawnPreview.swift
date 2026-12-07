#if os(macOS)
    import AppKit
    import SwiftUI

    /// DrawnPreview shows in SwiftUI a row AppKit draws, as the conversation draws it: a drawn layout
    /// has no SwiftUI twin, so its gallery entry and its previews show the layout itself, never a
    /// copy to keep in step. It lays the row out at a width, at the zoom of the app, and draws it in
    /// the color scheme of its environment, through RowSnapshot.
    public struct DrawnPreview: View {
        let width: CGFloat
        let layout: (CGFloat) -> RowLayout
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.displayScale) private var displayScale

        /// DrawnPreview shows the row layout lays out at width.
        public init(width: CGFloat, layout: @escaping (CGFloat) -> RowLayout) {
            self.width = width
            self.layout = layout
        }

        public var body: some View {
            let row = layout(width)
            snapshot(of: row)
                .frame(width: row.width, height: row.height)
        }

        @ViewBuilder
        private func snapshot(of row: RowLayout) -> some View {
            if let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua),
                let image = RowSnapshot.image(of: row, appearance: appearance, scale: displayScale, background: nil)
            {
                Image(decorative: image, scale: displayScale)
            }
        }
    }

    extension GallerySample {
        /// A drawn row of the gallery: the faint accent fill of what the window shows, a symbol, the
        /// line of a chart and its dashed baseline.
        static func drawing(width: CGFloat) -> RowLayout {
            let height = Spacing.xl * 3
            let row = CGRect(x: 0, y: 0, width: width, height: height)
            let inner = row.insetBy(dx: Spacing.m, dy: Spacing.m)
            let icon = IconSize.medium.points
            let symbol = CGRect(x: inner.minX, y: inner.minY, width: icon, height: icon)
            let chart = CGRect(
                x: symbol.maxX + Spacing.s, y: inner.minY, width: inner.maxX - symbol.maxX - Spacing.s,
                height: inner.height)
            let values: [CGFloat] = [0.2, 0.5, 0.35, 0.8, 0.6, 0.9]
            let line = CGMutablePath()
            for (index, value) in values.enumerated() {
                let point = CGPoint(
                    x: chart.minX + chart.width * CGFloat(index) / CGFloat(values.count - 1),
                    y: chart.maxY - chart.height * value)
                if index == 0 { line.move(to: point) } else { line.addLine(to: point) }
            }
            let baseline = CGMutablePath()
            baseline.move(to: CGPoint(x: chart.minX, y: chart.maxY))
            baseline.addLine(to: CGPoint(x: chart.maxX, y: chart.maxY))
            return RowLayout(
                width: width, height: height,
                items: [
                    .fill(row, radius: Radius.card, color: .groupShownFill),
                    .symbol(.clock, frame: symbol, size: .medium, color: .accent, rotation: 0),
                    .stroke(
                        RowPath(baseline), color: .textSecondary, width: Spacing.hairline,
                        dash: [Spacing.xxxs, Spacing.xxxs]),
                    .stroke(RowPath(line), color: .accent, width: Spacing.xxxs, dash: []),
                ])
        }
    }

    #Preview("Light") {
        DrawnPreview(width: Size.inspector - Spacing.l * 2) { GallerySample.drawing(width: $0) }
            .previewSurface(.light)
    }

    #Preview("Dark") {
        DrawnPreview(width: Size.inspector - Spacing.l * 2) { GallerySample.drawing(width: $0) }
            .previewSurface(.dark)
    }
#endif
