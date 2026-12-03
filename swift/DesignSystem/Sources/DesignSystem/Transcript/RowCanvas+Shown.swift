#if os(macOS)
    import AppKit

    /// What the bands of a row show, which a test checks against the layout of the row and the
    /// frame of the row.
    extension RowCanvas {
        /// Whether every band that shows an image shows one drawn from the layout of the row, over
        /// the part of the row the band covers, whatever its bands drew before. The text being
        /// written redraws from the block it lands in down, so a band above a change keeps the
        /// image of the layout before.
        public var showsItsLayout: Bool {
            bands.values.allSatisfy { band in
                guard band.hasImage else { return true }
                guard let shown = band.shownLayout else { return false }
                guard let top = Self.changedTop(from: shown, to: rowLayout) else { return true }
                return contentOrigin.y + max(top - Self.inkOverhang, 0) >= band.frame.maxY
            }
        }

        /// The frames of the bands that show an image, in the coordinates of the row: the last one
        /// reaches below the row, as tall as the others.
        public var drawnBandFrames: [CGRect] {
            bands.values.filter(\.hasImage).map(\.frame)
        }

        /// Waits until the images the bands asked so far are drawn and shown, for the tests: a band
        /// shows the image it has until the one it asked, drawn away from the main thread, lands.
        @MainActor
        public static func drawingsLanded() async {
            await BandRenderer.drawingsLanded()
        }
    }
#endif
