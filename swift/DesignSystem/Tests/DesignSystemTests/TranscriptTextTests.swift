import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// The body text of the conversation looks as the design system draws it with SwiftUI: the same
/// font, weight and size, drawn with the same smoothing into an eight-bit image, pixel for pixel
/// over the conversation, light and dark.
@MainActor
@Suite struct TranscriptTextTests {
    static let sample = "The quick brown fox jumps over the lazy dog, and the agent reads the module."

    @Test func theBodyIsTheDesignSystemsBodyFont() throws {
        let text = NativeText.reading(AttributedString(Self.sample), style: .init(role: .text, readingSize: .medium))
        let font = try #require(text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        let body = NSFont.systemFont(ofSize: ReadingRole.text.size(at: .medium), weight: .regular)
        #expect(font.fontName == body.fontName)
        #expect(font.pointSize == body.pointSize)
    }

    @Test(arguments: [NSAppearance.Name.aqua, .darkAqua])
    func theBodyDrawsAsSwiftUIDrawsItOverTheConversation(appearance name: NSAppearance.Name) throws {
        let appearance = try #require(NSAppearance(named: name))
        let space = try #require(windowColorSpace())
        let reference = try #require(swiftUI(appearance))
        let drawn = try #require(transcript(appearance, colorSpace: space))
        // A wider or floating point image smooths the glyphs otherwise, bolder.
        #expect(drawn.bitsPerComponent == 8, "an eight-bit image")
        #expect(!drawn.bitmapInfo.contains(.floatComponents), "integer components")
        #expect(reference.width == drawn.width && reference.height == drawn.height)
        let background = try #require(surface(appearance))
        let differing = zip(
            pixels(reference, over: background, in: space), pixels(drawn, over: background, in: space)
        ).filter { abs(Int($0) - Int($1)) > 2 }.count
        #expect(differing == 0, "\(differing) channels differ from SwiftUI's drawing")
    }

    /// The color space of a window, which the bands of the conversation draw in.
    private func windowColorSpace() -> CGColorSpace? {
        let window = NSWindow(
            contentRect: CGRect(x: -10_000, y: -10_000, width: 10, height: 10), styleMask: .borderless,
            backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        return window.colorSpace?.cgColorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)
    }

    /// The background of the conversation, in an appearance.
    private func surface(_ appearance: NSAppearance) -> CGColor? {
        var color: CGColor?
        appearance.performAsCurrentDrawingAppearance { color = NativeColor.surface.nsColor.cgColor }
        return color
    }

    private func swiftUI(_ appearance: NSAppearance) -> CGImage? {
        let view = Text(Self.sample)
            .font(ReadingRole.text.font(at: .medium))
            .foregroundStyle(Color(nsColor: NativeColor.textPrimary.nsColor))
            .frame(width: 600, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .environment(\.colorScheme, appearance.name == .darkAqua ? .dark : .light)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        return renderer.cgImage
    }

    private func transcript(_ appearance: NSAppearance, colorSpace space: CGColorSpace) -> CGImage? {
        let text = NativeText.reading(AttributedString(Self.sample), style: .init(role: .text, readingSize: .medium))
        let block = TextBlock(text, width: 600)
        var layout = RowLayout(width: 600, height: block.size.height)
        layout.items = [.text(block, origin: .zero, clip: nil)]
        let paint = RowPaint(
            layout: layout, origin: .zero, hovered: nil, isHovered: false, selectedRanges: [:], appearance: appearance,
            scale: 2, colorSpace: space)
        return RowPainter.image(of: paint, in: CGRect(x: 0, y: 0, width: 600, height: block.size.height))
    }

    /// The pixels of an image drawn over a background, as a window composes them.
    private func pixels(_ image: CGImage, over background: CGColor, in space: CGColorSpace) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        guard
            let context = CGContext(
                data: &pixels, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return [] }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(background)
        context.fill(all)
        context.draw(image, in: all)
        return pixels
    }
}
