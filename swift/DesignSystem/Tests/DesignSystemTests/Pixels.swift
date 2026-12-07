import CoreGraphics

/// Pixels reads the pixels of an image, its first row its top, in sRGB with premultiplied alpha.
struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// The pixels of image, nil when it cannot be drawn into a bitmap.
    init?(_ image: CGImage) {
        width = image.width
        height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        self.bytes = bytes
    }

    /// The red, green, blue and alpha of the pixel at x, y.
    func rgba(x column: Int, y row: Int) -> [UInt8] {
        let start = (row * width + column) * 4
        return Array(bytes[start..<start + 4])
    }

    /// The alpha of the pixel at x, y.
    func alpha(x column: Int, y row: Int) -> UInt8 {
        rgba(x: column, y: row)[3]
    }
}
