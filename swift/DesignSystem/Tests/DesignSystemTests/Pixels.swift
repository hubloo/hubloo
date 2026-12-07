import CoreGraphics

/// Pixels reads the pixels of an image, its first row its top, in sRGB with premultiplied alpha.
struct Pixels {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// The pixels of image, nil when it cannot be drawn into a bitmap.
    init?(_ image: CGImage) {
        let (columns, rows) = (image.width, image.height)
        width = columns
        height = rows
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var bytes = [UInt8](repeating: 0, count: columns * rows * 4)
        // The context writes through the pointer as it draws: both stay within the closure, where
        // the pointer is valid.
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: columns, height: rows, bitsPerComponent: 8,
                    bytesPerRow: columns * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: columns, height: rows))
            return true
        }
        guard drawn else { return nil }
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
