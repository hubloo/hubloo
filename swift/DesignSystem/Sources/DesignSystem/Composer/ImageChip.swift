import SwiftUI

/// An image cropped to fill a rounded square: the thumbnail of an image a message carries.
public struct ImageThumbnail: View {
    let image: CGImage
    let side: CGFloat

    /// The thumbnail of image, side points a side.
    public init(_ image: CGImage, side: CGFloat) {
        self.image = image
        self.side = side
    }

    public var body: some View {
        Image(decorative: image, scale: 1)
            .resizable()
            .interpolation(.high)
            .scaledToFill()
            .frame(width: side, height: side)
            .clipShape(.rect(cornerRadius: Radius.small))
    }
}

/// An image attached to the message the composer writes: its thumbnail, and a round button at its
/// corner that takes it out of the message.
public struct ImageChip: View {
    let image: CGImage
    let onRemove: () -> Void

    /// The chip of image; onRemove takes it out of the message.
    public init(_ image: CGImage, onRemove: @escaping () -> Void) {
        self.image = image
        self.onRemove = onRemove
    }

    public var body: some View {
        ImageThumbnail(image, side: Size.imageChip)
            .accessibilityElement()
            .accessibilityLabel(LocalizedStringResource("Attached image", bundle: #bundle))
            .accessibilityAction(named: LocalizedStringResource("Remove the image", bundle: #bundle), onRemove)
            .overlay(alignment: .topTrailing) {
                RoundIconButton(
                    symbol: .close, help: String(localized: "Remove the image", bundle: #bundle), action: onRemove
                )
                .offset(x: Spacing.xxs, y: -Spacing.xxs)
            }
            .padding(.top, Spacing.xxs)
            .padding(.trailing, Spacing.xxs)
    }
}

#Preview("Light") {
    ImageChipPreview().previewSurface(.light)
}

#Preview("Dark") {
    ImageChipPreview().previewSurface(.dark)
}

private struct ImageChipPreview: View {
    var body: some View {
        HStack(spacing: Spacing.s) {
            if let image = Self.sample {
                ImageChip(image) {}
                ImageThumbnail(image, side: Size.queuedImage)
            }
        }
    }

    /// A gradient drawn as a sample image.
    static var sample: CGImage? {
        let side = 96
        guard
            let context = CGContext(
                data: nil, width: side * 2, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
            let gradient = CGGradient(
                colorsSpace: CGColorSpaceCreateDeviceRGB(),
                colors: [CGColor(gray: 0.3, alpha: 1), CGColor(gray: 0.9, alpha: 1)] as CFArray, locations: nil)
        else { return nil }
        context.drawLinearGradient(
            gradient, start: .zero, end: CGPoint(x: side * 2, y: side), options: [])
        return context.makeImage()
    }
}
