#if os(macOS)
    import AppKit

    /// RowSnapshot draws a whole row into an image, as its bands draw it in the conversation: for
    /// the screenshots of the cards and the drawn previews of the gallery, never for the
    /// conversation, which draws its rows band by band. A spinner, which turns on a layer of its own
    /// over the conversation, is drawn still, as it stands before it turns. It draws on any thread.
    public enum RowSnapshot {
        /// The image of layout, its whole width and height, in appearance, at scale pixels a point,
        /// in sRGB; laid on background when given, clear out of its items otherwise. nil for an
        /// empty row.
        public static func image(
            of layout: RowLayout, appearance: NSAppearance, scale: CGFloat, background: NativeColor?
        ) -> CGImage? {
            let frame = CGRect(x: 0, y: 0, width: layout.width, height: layout.height)
            var drawn = layout
            if let background { drawn.items.insert(.fill(frame, radius: 0, color: background), at: 0) }
            guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
            let paint = RowPaint(
                layout: drawn, origin: .zero, hovered: nil, isHovered: false, selectedRanges: [:],
                appearance: appearance, scale: scale, colorSpace: space, drawsSpinners: true)
            return RowPainter.image(of: paint, in: frame)
        }
    }
#endif
